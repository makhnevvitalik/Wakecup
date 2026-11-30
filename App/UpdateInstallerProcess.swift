import AppKit
import Darwin
import Foundation

@MainActor
struct UpdateInstallerProcess {
    private nonisolated static let ready: UInt8 = 0x41
    private nonisolated static let accepted: UInt8 = 0x42
    private nonisolated static let handoffTimeout: TimeInterval = 25

    nonisolated static func start(executable: URL, transaction: UpdateTransaction,
                                  timeout: TimeInterval = handoffTimeout) throws -> UpdateHandoff {
        var readyForHandoff = false
        defer { if !readyForHandoff { transaction.removeStaging() } }
        try Task.checkCancellation()
        let worker = Process()
        let input = Pipe()
        let output = Pipe()
        let permission = input.fileHandleForWriting
        guard fcntl(permission.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw UpdatePackage.Failure.launch
        }
        worker.executableURL = executable
        worker.arguments = ["--finish-update", transaction.directory.path, String(getpid())]
        worker.standardInput = input
        worker.standardOutput = output
        worker.standardError = FileHandle.nullDevice
        try worker.run()

        func stopWorker() {
            try? permission.close()
            if worker.isRunning { worker.terminate() }
        }

        do {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            guard try readSignal(from: output.fileHandleForReading, deadline: deadline) == ready else {
                throw UpdatePackage.Failure.invalidApplication
            }
        } catch {
            stopWorker()
            throw error
        }
        readyForHandoff = true
        var pending = true
        return UpdateHandoff(accept: {
            guard pending else { throw UpdatePackage.Failure.launch }
            try permission.write(contentsOf: Data([accepted]))
            pending = false
            try? permission.close()
        }, cancel: {
            guard pending else { return }
            pending = false
            stopWorker()
            transaction.removeStaging()
        })
    }

    private nonisolated static func readSignal(from input: FileHandle, deadline: TimeInterval) throws -> UInt8? {
        var descriptor = pollfd(fd: input.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            let status = poll(&descriptor, 1, 50)
            if status > 0 { return try input.read(upToCount: 1)?.first }
            if status < 0 && errno != EINTR { throw UpdatePackage.Failure.launch }
        }
        throw UpdatePackage.Failure.launch
    }

    static func run(arguments: [String]) -> Never {
        let bundle = Bundle.main
        guard arguments.count == 4, let pid = Int32(arguments[3]), pid > 1, getppid() == pid,
              geteuid() != 0, let parent = try? recoveryProcess(pid), parent.effectiveUID == geteuid(),
              let executable = bundle.executableURL, UpdateTransaction.canonicalPath(executable) == parent.executable,
              let currentPath = UpdateTransaction.canonicalPath(bundle.bundleURL),
              let installed = UpdatePackage.Identity(bundle: bundle) else { exit(1) }
        let current = URL(fileURLWithPath: currentPath, isDirectory: true)
        guard let currentEntry = UpdateTransaction.directoryEntry(current) else { exit(1) }
        let transaction = UpdateTransaction(current: current, directory: URL(fileURLWithPath: arguments[2], isDirectory: true))

        do { try transaction.validateLocation() }
        catch { exit(1) }
        guard let incomingEntry = UpdateTransaction.directoryEntry(transaction.candidate) else { exit(1) }
        let package: UpdatePackage
        do {
            let key = try UpdatePackage.signingKey(at: current)
            guard let proposedBundle = Bundle(url: transaction.candidate),
                  let proposed = UpdatePackage.Identity(bundle: proposedBundle) else {
                throw UpdatePackage.Failure.invalidApplication
            }
            let envelope = try FileHandle(forReadingFrom: transaction.manifest)
            let signed = try envelope.read(upToCount: UpdatePackage.manifestLimit + 1) ?? Data()
            package = try UpdatePackage.verified(signed, key: key, releaseTag: "v" + proposed.version, installed: installed)
            guard proposed == package.identity else { throw UpdatePackage.Failure.invalidApplication }
            _ = try UpdatePackage.signingKey(at: transaction.candidate)
            let output = FileHandle.standardOutput
            guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw UpdatePackage.Failure.launch }
            try output.write(contentsOf: Data([ready]))
            // A regular quit can close the pipe while preparation is still in progress.
            let deadline = ProcessInfo.processInfo.systemUptime + handoffTimeout
            guard try readSignal(from: .standardInput, deadline: deadline) == accepted else {
                throw UpdatePackage.Failure.launch
            }
            while try recoveryProcess(pid)?.identity == parent.identity {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw UpdatePackage.Failure.launch }
                Thread.sleep(forTimeInterval: 0.05)
            }
        } catch {
            transaction.removeStaging()
            exit(1)
        }

        do {
            try transaction.validateLocation()
            guard UpdateTransaction.directoryEntry(current) == currentEntry,
                  UpdateTransaction.directoryEntry(transaction.candidate) == incomingEntry else {
                throw UpdatePackage.Failure.location
            }
            // Keep the same per-user lock used by the app while changing its bundle path.
            try withApplicationLock { try transaction.exchange() }
        } catch {
            transaction.removeStaging()
            launch(current) { _ in offerDiskImage(for: package, previousVersionRestored: false) }
            RunLoop.main.run()
            exit(1)
        }

        launch(current) { started in
            if started {
                if (try? FileManager.default.trashItem(at: transaction.candidate, resultingItemURL: nil)) != nil {
                    transaction.removeStaging()
                }
                exit(0)
            }
            do {
                try withApplicationLock {
                    guard UpdateTransaction.directoryEntry(current) == incomingEntry,
                          UpdateTransaction.directoryEntry(transaction.candidate) == currentEntry else {
                        throw UpdatePackage.Failure.location
                    }
                    try transaction.exchange()
                }
                transaction.removeStaging()
                launch(current) { _ in offerDiskImage(for: package, previousVersionRestored: true) }
            } catch {
                UpdateFailurePrompt().showPreservedBackup(transaction.candidate)
                exit(1)
            }
        }
        RunLoop.main.run()
        exit(1)
    }

    private static func withApplicationLock(_ action: () throws -> Void) throws {
        let fd = open(AutomationSocket.systemPath + ".lock", O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw UpdatePackage.Failure.replacement }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw UpdatePackage.Failure.replacement }
        try action()
    }

    private static func launch(_ app: URL, completion: @escaping @MainActor (Bool) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { application, error in
            let started = error == nil && application?.bundleURL.flatMap(UpdateTransaction.canonicalPath) == app.path
            DispatchQueue.main.async { completion(started) }
        }
    }

    private static func offerDiskImage(for package: UpdatePackage, previousVersionRestored: Bool) {
        Task { @MainActor in
            let prompt = UpdateFailurePrompt()
            guard prompt.confirmDiskImage(previousVersionRestored: previousVersionRestored) else { exit(1) }
            let download = Task {
                let session = UpdateDownload.makeSession()
                defer { session.invalidateAndCancel() }
                let image = try await UpdateDownload.diskImage(for: package, using: session)
                try image.open { NSWorkspace.shared.open($0) }
            }
            let progress = prompt.showDiskImageProgress { download.cancel() }
            let result = await download.result
            progress.close()
            if case .failure = result, !download.isCancelled { prompt.showDiskImageFailure() }
            exit(1)
        }
    }
}
