import Foundation

@main
struct UpdateInstallationTests {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wakecup-installer-tests-\(UUID())",
                                                                                isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let release = AvailableRelease(tag: "v2.0.0", url: UpdateChecker.repositoryURL, canInstall: true)
        let defaultsName = "wakecup-installer-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let helper = PrivilegedHelperController(defaults: defaults, inspectInstallation: { .init(state: .missing) })
        let model = helperTestModel(defaults: defaults, helper: helper)
        let downloadFolder = root.appendingPathComponent("Prepared")
        let image = UpdateDownload.DiskImage(url: downloadFolder.appendingPathComponent("Wakecup.dmg"),
                                             directory: downloadFolder)
        var openSucceeds = false
        var opened: [URL] = []
        let installer = UpdateInstallation(model: model, prepare: { _ in
            try FileManager.default.createDirectory(at: downloadFolder, withIntermediateDirectories: false)
            try Data([0]).write(to: image.url)
            return image
        }, openDiskImage: { url in
            opened.append(url)
            return openSucceeds
        })
        var quitRequests = 0
        var quitAfterOpen = false
        model.quitRequested = { [weak model, weak installer] in
            quitRequests += 1
            quitAfterOpen = opened == [image.url, image.url] && model?.installingUpdate == false
                && installer?.cancelPreparationForQuit(then: {}) == false
                && FileManager.default.fileExists(atPath: image.url.path)
        }

        try expect(installer.state == .idle && opened.isEmpty,
                   "A signed release offers manual download and waits for the user's click")
        try expect(installer.install(release) && !installer.install(release),
                   "Only the first click may start a download while an attempt is in progress")
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state == .failed(.init(releaseTag: release.tag, reason: .openDiskImage)) && opened == [image.url],
                   "The first action opens the prepared DMG and reports an open failure")
        try expect(quitRequests == 0, "Wakecup must stay running if macOS refuses to open the DMG")
        try expect(!FileManager.default.fileExists(atPath: downloadFolder.path),
                   "An image that could not open must not leave a duplicate download")
        installer.clearFailure()
        try expect(installer.state == .idle, "Clearing the failure returns the installer to idle")

        openSucceeds = true
        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(quitRequests == 1 && quitAfterOpen,
                   "Wakecup must request quit only after opening the DMG and releasing the installation task")
        try expect(installer.state == .idle && FileManager.default.fileExists(atPath: image.url.path),
                   "The opened image remains available for manual installation")

        let invalidInstaller = UpdateInstallation(model: model, prepare: { _ in
            throw UpdatePackage.Failure.invalidPackage
        }, openDiskImage: { opened.append($0); return true })
        invalidInstaller.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(invalidInstaller.state == .failed(.init(releaseTag: release.tag, reason: .verification))
                   && opened == [image.url, image.url],
                   "A rejected image reports a verification error before it can open")
        try expect(quitRequests == 1, "Wakecup must stay running when verification fails")

        let interruptedInstaller = UpdateInstallation(model: model, prepare: { _ in
            throw URLError(.notConnectedToInternet)
        }, openDiskImage: { opened.append($0); return true })
        interruptedInstaller.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(interruptedInstaller.state == .failed(.init(releaseTag: release.tag, reason: .download))
                   && opened == [image.url, image.url] && quitRequests == 1,
                   "A failed download records the attempted version and keeps Wakecup running")

        let lateFolder = root.appendingPathComponent("LateDownload")
        try FileManager.default.createDirectory(at: lateFolder, withIntermediateDirectories: false)
        let lateImage = UpdateDownload.DiskImage(url: lateFolder.appendingPathComponent("Wakecup.dmg"), directory: lateFolder)
        try Data([0]).write(to: lateImage.url)
        var finishDownload: CheckedContinuation<UpdateDownload.DiskImage, Never>?
        var lateOpens = 0
        let cancelledInstaller = UpdateInstallation(model: model, prepare: { _ in
            await withCheckedContinuation { finishDownload = $0 }
        }, openDiskImage: { _ in lateOpens += 1; return true })
        cancelledInstaller.install(release)
        try await waitUntil { finishDownload != nil }
        try expect(cancelledInstaller.state == .downloading(release), "The active download identifies the selected release")
        var downloadCancelled = false
        try expect(cancelledInstaller.cancelPreparationForQuit { downloadCancelled = true },
                   "Quit must cancel an in-flight About window download")
        finishDownload?.resume(returning: lateImage)
        try await waitUntil { downloadCancelled }
        try expect(lateOpens == 0 && quitRequests == 1 && !model.installingUpdate
                   && !FileManager.default.fileExists(atPath: lateFolder.path)
                   && FileManager.default.fileExists(atPath: image.url.path),
                   "Cancellation discards only the late download and never opens it")
        try expect(cancelledInstaller.state == .idle, "Cancellation clears the active attempt without a failure")
        print("PASS: DMG download, verification, retry, cancellation and quit after opening")
    }

    @MainActor private static func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !condition() {
            guard clock.now < deadline else { throw WakecupError(message: "Installer test timed out") }
            try await clock.sleep(for: .milliseconds(10))
        }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WakecupError(message: message) }
    }
}
