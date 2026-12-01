import Combine
import Foundation

enum UpdateInstallationFailure: Equatable { case verification, diskImage }

enum UpdateInstallationState: Equatable {
    case unavailable
    case ready
    case working
    case opened
    case failed(UpdateInstallationFailure)
}

@MainActor
protocol UpdateInstallationActions: AnyObject {
    var canStart: Bool { get }
    var changes: AnyPublisher<Void, Never> { get }
    func state(for release: AvailableRelease?) -> UpdateInstallationState
    func install(_ release: AvailableRelease)
    func clearFailure()
}

@MainActor
final class UpdateInstallation: UpdateInstallationActions {
    private struct Result {
        let tag: String
        let state: UpdateInstallationState
    }

    private let model: SessionModel
    private let prepare: (AvailableRelease) async throws -> UpdateDownload.DiskImage
    private let openDiskImage: (URL) -> Bool
    @Published private var result: Result?
    @Published private var preparation: Task<Void, Never>?

    init(model: SessionModel,
         prepare: @escaping (AvailableRelease) async throws -> UpdateDownload.DiskImage,
         openDiskImage: @escaping (URL) -> Bool) {
        self.model = model
        self.prepare = prepare
        self.openDiskImage = openDiskImage
    }

    var canStart: Bool { model.canInstallUpdate }
    var changes: AnyPublisher<Void, Never> {
        let eligibility = model.objectWillChange.merge(with: model.helperStatuses.map { _ in () })
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.canStart == true }
            .removeDuplicates()
        return Publishers.Merge3($result.map { _ in () }, $preparation.map { _ in () }, eligibility.map { _ in () })
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    func state(for release: AvailableRelease?) -> UpdateInstallationState {
        guard let release, release.canInstall else { return .unavailable }
        if preparation != nil { return .working }
        guard let result, result.tag == release.tag else { return .ready }
        return result.state
    }

    func clearFailure() {
        if case .failed = result?.state { result = nil }
    }

    func install(_ release: AvailableRelease) {
        guard release.canInstall, preparation == nil, model.beginUpdateInstallation() else { return }
        result = nil
        preparation = Task {
            defer {
                preparation = nil
                model.endUpdateInstallation()
            }
            do {
                try Task.checkCancellation()
                let image = try await prepare(release)
                try image.open(using: openDiskImage)
                result = Result(tag: release.tag, state: .opened)
            } catch {
                guard !Task.isCancelled else { return }
                let failure: UpdateInstallationFailure
                switch error {
                case UpdatePackage.Failure.invalidManifest, UpdatePackage.Failure.invalidPackage, UpdatePackage.Failure.invalidApplication:
                    failure = .verification
                default:
                    failure = .diskImage
                }
                result = Result(tag: release.tag, state: .failed(failure))
            }
        }
    }

    func cancelPreparationForQuit(then completion: @escaping () -> Void) -> Bool {
        guard let preparation else { return false }
        preparation.cancel()
        Task {
            await preparation.value
            completion()
        }
        return true
    }
}
