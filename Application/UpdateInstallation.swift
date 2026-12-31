import Combine
import Foundation

struct UpdateInstallationFailure: Equatable {
    enum Reason { case verification, download, openDiskImage }

    let releaseTag: String
    let reason: Reason
}

enum UpdateInstallationBlock: Equatable { case session, recovery, helper }

enum UpdateInstallationState: Equatable {
    case idle
    case downloading(AvailableRelease)
    case failed(UpdateInstallationFailure)

    var downloadingRelease: AvailableRelease? {
        guard case let .downloading(release) = self else { return nil }
        return release
    }
}

@MainActor
protocol UpdateInstallationActions: AnyObject {
    var blocker: UpdateInstallationBlock? { get }
    var changes: AnyPublisher<Void, Never> { get }
    var state: UpdateInstallationState { get }
    func install(_ release: AvailableRelease) -> Bool
    func clearFailure()
}

@MainActor
final class UpdateInstallation: UpdateInstallationActions {
    private struct Preparation {
        let release: AvailableRelease
        let task: Task<Void, Never>
    }

    private let model: SessionModel
    private let prepare: (AvailableRelease) async throws -> UpdateDownload.DiskImage
    private let openDiskImage: (URL) -> Bool
    @Published private var failure: UpdateInstallationFailure?
    @Published private var preparation: Preparation?

    init(model: SessionModel,
         prepare: @escaping (AvailableRelease) async throws -> UpdateDownload.DiskImage,
         openDiskImage: @escaping (URL) -> Bool) {
        self.model = model
        self.prepare = prepare
        self.openDiskImage = openDiskImage
    }

    var blocker: UpdateInstallationBlock? { model.updateInstallationBlock }
    var changes: AnyPublisher<Void, Never> {
        let eligibility = model.objectWillChange.merge(with: model.helperStatuses.map { _ in () })
            .receive(on: DispatchQueue.main)
            .map { [weak self] _ in self?.blocker }
            .removeDuplicates()
        return Publishers.Merge3($failure.map { _ in () }, $preparation.map { _ in () }, eligibility.map { _ in () })
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    var state: UpdateInstallationState {
        if let preparation { return .downloading(preparation.release) }
        guard let failure else { return .idle }
        return .failed(failure)
    }

    func clearFailure() {
        if failure != nil { failure = nil }
    }

    @discardableResult
    func install(_ release: AvailableRelease) -> Bool {
        guard release.canInstall, preparation == nil, model.beginUpdateInstallation() else { return false }
        clearFailure()
        let task = Task {
            do {
                defer {
                    preparation = nil
                    model.endUpdateInstallation()
                }
                try Task.checkCancellation()
                let image = try await prepare(release)
                try await image.open(using: openDiskImage)
            } catch {
                guard !Task.isCancelled else { return }
                let reason: UpdateInstallationFailure.Reason
                switch error {
                case UpdatePackage.Failure.invalidManifest, UpdatePackage.Failure.invalidPackage, UpdatePackage.Failure.invalidApplication:
                    reason = .verification
                case UpdatePackage.Failure.launch:
                    reason = .openDiskImage
                default:
                    reason = .download
                }
                failure = UpdateInstallationFailure(releaseTag: release.tag, reason: reason)
                return
            }
            // The normal quit handler cancels in-flight downloads.
            model.quit()
        }
        preparation = Preparation(release: release, task: task)
        return true
    }

    func cancelPreparationForQuit(then completion: @escaping () -> Void) -> Bool {
        guard let task = preparation?.task else { return false }
        task.cancel()
        Task {
            await task.value
            completion()
        }
        return true
    }
}
