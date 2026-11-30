import Combine
import Foundation

enum UpdateInstallationRoute: Equatable { case replacement, diskImage }

enum UpdateInstallationFailure: Equatable { case verification, preparation, diskImage }

enum UpdateReplacementRestriction: Equatable { case location, launchPolicy }

enum UpdateInstallationState: Equatable {
    case unavailable
    case working
    case ready(route: UpdateInstallationRoute, restriction: UpdateReplacementRestriction?, failure: UpdateInstallationFailure?)
}

@MainActor
protocol UpdateInstallationActions: AnyObject {
    var canStart: Bool { get }
    var changes: AnyPublisher<Void, Never> { get }
    func state(for release: AvailableRelease?) -> UpdateInstallationState
    func install(_ release: AvailableRelease)
    func clearFailure()
}

struct UpdateHandoff {
    let accept: @MainActor () throws -> Void
    let cancel: @MainActor () -> Void
}

enum PreparedUpdate {
    case replacement(UpdateHandoff)
    case diskImage(UpdateDownload.DiskImage)
}

@MainActor
final class UpdateInstallation: UpdateInstallationActions {
    private struct Offer {
        let tag: String
        var route: UpdateInstallationRoute = .replacement
        var restriction: UpdateReplacementRestriction?
        var failure: UpdateInstallationFailure?
    }

    private let model: SessionModel
    private let prepare: (AvailableRelease, UpdateInstallationRoute) async throws -> PreparedUpdate
    private let openDiskImage: (URL) -> Bool
    private let restart: () -> Void
    @Published private var offer: Offer?
    @Published private var preparation: Task<Void, Never>?
    private var restarting = false

    init(model: SessionModel,
         prepare: @escaping (AvailableRelease, UpdateInstallationRoute) async throws -> PreparedUpdate,
         openDiskImage: @escaping (URL) -> Bool, restart: @escaping () -> Void) {
        self.model = model
        self.prepare = prepare
        self.openDiskImage = openDiskImage
        self.restart = restart
    }

    var canStart: Bool { model.canInstallUpdate }
    var changes: AnyPublisher<Void, Never> {
        let eligibility = model.objectWillChange.merge(with: model.helperStatuses.map { _ in () })
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.canStart == true }
            .removeDuplicates()
        return Publishers.Merge3($offer.map { _ in () }, $preparation.map { _ in () }, eligibility.map { _ in () })
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    func state(for release: AvailableRelease?) -> UpdateInstallationState {
        guard let release, release.canInstall else { return .unavailable }
        if preparation != nil || restarting { return .working }
        let offer = offer(for: release)
        return .ready(route: offer.route, restriction: offer.restriction, failure: offer.failure)
    }

    private func offer(for release: AvailableRelease) -> Offer {
        if let offer, offer.tag == release.tag { return offer }
        return Offer(tag: release.tag)
    }

    func clearFailure() {
        if offer?.failure != nil { offer?.failure = nil }
    }

    func install(_ release: AvailableRelease) {
        guard release.canInstall, preparation == nil, model.beginUpdateInstallation() else { return }
        var activeOffer = offer(for: release)
        activeOffer.failure = nil
        preparation = Task {
            defer {
                preparation = nil
                if !restarting { model.endUpdateInstallation() }
            }
            do {
                try Task.checkCancellation()
                switch try await prepare(release, activeOffer.route) {
                case let .replacement(handoff):
                    do {
                        try Task.checkCancellation()
                        try handoff.accept()
                    } catch {
                        handoff.cancel()
                        throw error
                    }
                    restarting = true
                    restart()
                case let .diskImage(image):
                    try image.open(using: openDiskImage)
                    activeOffer.restriction = nil
                    offer = activeOffer
                }
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case UpdatePackage.Failure.location, UpdatePackage.Failure.replacement:
                    if activeOffer.route == .replacement {
                        activeOffer.route = .diskImage
                        activeOffer.restriction = .location
                    } else {
                        activeOffer.failure = .diskImage
                    }
                case UpdatePackage.Failure.launchPolicy:
                    activeOffer.route = .diskImage
                    activeOffer.restriction = .launchPolicy
                case UpdatePackage.Failure.invalidManifest, UpdatePackage.Failure.invalidPackage, UpdatePackage.Failure.invalidApplication:
                    activeOffer.failure = .verification
                default:
                    activeOffer.failure = activeOffer.route == .diskImage ? .diskImage : .preparation
                }
                offer = activeOffer
            }
        }
    }

    func cancelPreparationForQuit(then completion: @escaping () -> Void) -> Bool {
        guard !restarting, let preparation else { return false }
        preparation.cancel()
        Task {
            await preparation.value
            completion()
        }
        return true
    }
}
