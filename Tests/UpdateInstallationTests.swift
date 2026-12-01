import Foundation

@main
struct UpdateInstallationTests {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wakecup-installer-tests-\(UUID())",
                                                                                isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let release = AvailableRelease(tag: "v2.0.0", url: UpdateChecker.latestReleaseURL, canInstall: true)
        let nextRelease = AvailableRelease(tag: "v3.0.0", url: UpdateChecker.latestReleaseURL, canInstall: true)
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

        try expect(installer.state(for: release) == .ready && opened.isEmpty,
                   "A signed release offers manual download and waits for the user's click")
        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state(for: release) == .failed(.diskImage) && opened == [image.url],
                   "The first action opens the prepared DMG and reports an open failure")
        try expect(!FileManager.default.fileExists(atPath: downloadFolder.path),
                   "An image that could not open must not leave a duplicate download")
        installer.clearFailure()
        try expect(installer.state(for: release) == .ready, "Clearing the failure leaves the download available")

        openSucceeds = true
        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state(for: release) == .opened && opened == [image.url, image.url],
                   "Opening the DMG publishes the manual installation state")
        try expect(installer.state(for: nextRelease) == .ready && FileManager.default.fileExists(atPath: image.url.path),
                   "The success state belongs to this release and the opened image remains available")

        let invalidInstaller = UpdateInstallation(model: model, prepare: { _ in
            throw UpdatePackage.Failure.invalidPackage
        }, openDiskImage: { opened.append($0); return true })
        invalidInstaller.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(invalidInstaller.state(for: release) == .failed(.verification) && opened == [image.url, image.url],
                   "A rejected image reports a verification error before it can open")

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
        var downloadCancelled = false
        try expect(cancelledInstaller.cancelPreparationForQuit { downloadCancelled = true },
                   "Quit must cancel an in-flight About window download")
        finishDownload?.resume(returning: lateImage)
        try await waitUntil { downloadCancelled }
        try expect(lateOpens == 0 && !model.installingUpdate && !FileManager.default.fileExists(atPath: lateFolder.path)
                   && FileManager.default.fileExists(atPath: image.url.path),
                   "Cancellation discards only the late download and never opens it")
        print("PASS: Direct DMG download, verification, retry and quit cancellation")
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
