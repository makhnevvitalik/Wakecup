import Foundation

@main
struct UpdateInstallationTests {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wakecup-installer-tests-\(UUID())",
                                                                                isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Wakecup.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        let worker = root.appendingPathComponent("worker.sh")
        try """
        #!/bin/sh
        printf A
        if [ "$(/bin/cat)" = B ]; then /usr/bin/touch "$2/accepted"; fi
        """.write(to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)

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
        var routes: [UpdateInstallationRoute] = []
        var openSucceeds = false
        var opened: [URL] = []
        var restarts = 0
        let installer = UpdateInstallation(model: model, prepare: { _, route in
            routes.append(route)
            if route == .replacement { throw UpdatePackage.Failure.location }
            try FileManager.default.createDirectory(at: downloadFolder, withIntermediateDirectories: false)
            try Data([0]).write(to: image.url)
            return .diskImage(image)
        }, openDiskImage: { url in
            opened.append(url)
            return openSucceeds
        }, restart: { restarts += 1 })

        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state(for: release) == .ready(route: .diskImage, restriction: .location, failure: nil),
                   "A replacement location failure offers the DMG for that release")
        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state(for: release) == .ready(route: .diskImage, restriction: .location, failure: .diskImage),
                   "An open failure keeps the DMG action and reports a typed failure")
        try expect(!FileManager.default.fileExists(atPath: downloadFolder.path),
                   "An image that could not open must not leave a duplicate download")
        installer.clearFailure()
        try expect(installer.state(for: release) == .ready(route: .diskImage, restriction: .location, failure: nil),
                   "Dismissing the failure keeps the chosen route")
        openSucceeds = true
        installer.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(installer.state(for: release) == .ready(route: .diskImage, restriction: nil, failure: nil),
                   "Opening the DMG removes the obsolete location message and keeps the DMG action")
        try expect(installer.state(for: nextRelease) == .ready(route: .replacement, restriction: nil, failure: nil),
                   "A different release starts with replacement")
        try expect(routes == [.replacement, .diskImage, .diskImage] && opened == [image.url, image.url],
                   "A retry opens the disk image without trying to replace the app")
        try expect(restarts == 0 && FileManager.default.fileExists(atPath: image.url.path),
                   "Opening a disk image leaves Wakecup running and keeps the file for the user")

        let denyingWorker = root.appendingPathComponent("denying-worker.sh")
        try "#!/bin/sh\nprintf C\n".write(to: denyingWorker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denyingWorker.path)
        let deniedStage = try UpdateTransaction.prepare(for: app)
        let deniedInstaller = UpdateInstallation(model: model, prepare: { _, _ in
            .replacement(try UpdateInstallerProcess.start(executable: denyingWorker, transaction: deniedStage, timeout: 2))
        }, openDiskImage: { _ in false }, restart: { restarts += 1 })
        deniedInstaller.install(release)
        try await waitUntil { !model.installingUpdate }
        try expect(deniedInstaller.state(for: release) == .ready(route: .diskImage, restriction: .launchPolicy, failure: nil)
                   && restarts == 0 && FileManager.default.fileExists(atPath: app.path)
                   && !FileManager.default.fileExists(atPath: deniedStage.directory.path),
                   "A launch policy denial must keep the current app open, remove staging and offer the DMG")

        let transaction = try UpdateTransaction.prepare(for: app)
        var resumePreparation: CheckedContinuation<PreparedUpdate, Never>?
        let quittingInstaller = UpdateInstallation(model: model, prepare: { _, _ in
            await withCheckedContinuation { resumePreparation = $0 }
        }, openDiskImage: { _ in false }, restart: { restarts += 1 })
        quittingInstaller.install(release)
        try await waitUntil { resumePreparation != nil }
        let handoff = try UpdateInstallerProcess.start(executable: worker, transaction: transaction, timeout: 2)
        let approval = transaction.directory.appendingPathComponent("accepted")
        try expect(!FileManager.default.fileExists(atPath: approval.path), "Worker readiness does not authorize the exchange")
        var canQuit = false
        try expect(quittingInstaller.cancelPreparationForQuit { canQuit = true }, "Quitting waits for in-flight preparation")
        resumePreparation?.resume(returning: .replacement(handoff))
        try await waitUntil { canQuit }
        try expect(!model.installingUpdate && restarts == 0, "A cancelled handoff never restarts the app")
        try expect(!FileManager.default.fileExists(atPath: transaction.directory.path), "Cancelling the handoff removes staging")

        let lateFolder = root.appendingPathComponent("LateDownload")
        try FileManager.default.createDirectory(at: lateFolder, withIntermediateDirectories: false)
        let lateImage = UpdateDownload.DiskImage(url: lateFolder.appendingPathComponent("Wakecup.dmg"),
                                                 directory: lateFolder)
        try Data([0]).write(to: lateImage.url)
        var finishDownload: CheckedContinuation<PreparedUpdate, Never>?
        var lateOpens = 0
        let cancelledInstaller = UpdateInstallation(model: model, prepare: { _, route in
            if route == .replacement { throw UpdatePackage.Failure.location }
            return await withCheckedContinuation { finishDownload = $0 }
        }, openDiskImage: { _ in lateOpens += 1; return true }, restart: { restarts += 1 })
        cancelledInstaller.install(release)
        try await waitUntil { !model.installingUpdate }
        cancelledInstaller.install(release)
        try await waitUntil { finishDownload != nil }
        var downloadCancelled = false
        try expect(cancelledInstaller.cancelPreparationForQuit { downloadCancelled = true },
                   "Quit must cancel an in-flight About window download")
        finishDownload?.resume(returning: .diskImage(lateImage))
        try await waitUntil { downloadCancelled }
        try expect(lateOpens == 0 && !FileManager.default.fileExists(atPath: lateFolder.path)
                   && FileManager.default.fileExists(atPath: image.url.path),
                   "Cancellation must discard only the late download and never open it")

        let acceptedTransaction = try UpdateTransaction.prepare(for: app)
        let acceptedHandoff = try UpdateInstallerProcess.start(executable: worker, transaction: acceptedTransaction, timeout: 2)
        try acceptedHandoff.accept()
        let acceptedMarker = acceptedTransaction.directory.appendingPathComponent("accepted")
        try await waitUntil { FileManager.default.fileExists(atPath: acceptedMarker.path) }
        acceptedHandoff.cancel()
        try expect(FileManager.default.fileExists(atPath: acceptedMarker.path), "Only the worker owns an accepted stage")

        let slowWorker = root.appendingPathComponent("slow-worker.sh")
        try "#!/bin/sh\nexec /bin/sleep 5\n".write(to: slowWorker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slowWorker.path)
        let timedOut = try UpdateTransaction.prepare(for: app)
        do {
            _ = try UpdateInstallerProcess.start(executable: slowWorker, transaction: timedOut, timeout: 0.1)
            throw WakecupError(message: "Expected a worker readiness timeout")
        } catch UpdatePackage.Failure.launch {}
        try expect(!FileManager.default.fileExists(atPath: timedOut.directory.path), "A readiness timeout removes staging")
        try expect(FileManager.default.fileExists(atPath: app.path), "Cancellation and timeout leave the installed app intact")
        print("PASS: Update installation routing, quit cancellation and worker handoff")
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
