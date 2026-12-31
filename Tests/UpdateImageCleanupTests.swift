import Foundation

@main
struct UpdateImageCleanupTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wakecup-cleanup-tests-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let installed = UpdatePackage.Identity(version: "2.0.0", build: 27)
        precondition(UpdateImageCleanup.isInstalled(at: URL(fileURLWithPath: "/Applications/Wakecup.app")))
        precondition(!UpdateImageCleanup.isInstalled(at: URL(fileURLWithPath: "/Volumes/Wakecup/Wakecup.app")),
                     "Opening the app inside the image must not trigger cleanup")
        let bytes = Data("abc".utf8)
        let asset = UpdatePackage.Asset(bytes: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        func download(in directory: URL? = nil) throws -> UpdateDownload.DiskImage {
            let file = root.appendingPathComponent(UUID().uuidString)
            try bytes.write(to: file)
            let receipt = try UpdateImageCleanup.Receipt(file: file, asset: asset)
            return try UpdateDownload.DiskImage(moving: file, target: installed, receipt: receipt,
                                                temporaryDirectory: directory ?? root)
        }
        let manual = root.appendingPathComponent("Wakecup-2.0.0-universal.dmg")
        try bytes.write(to: manual)
        let pending = try download()
        let prepared = try download()
        try await pending.open { _ in true }
        func exists(_ file: URL) -> Bool { fm.fileExists(atPath: file.path) }
        let failedRoot = root.appendingPathComponent("failed")
        try fm.createDirectory(at: failedRoot, withIntermediateDirectories: false)
        let failed = try download(in: failedRoot)
        do {
            try await failed.open { _ in false }
            fatalError("macOS rejected the image")
        } catch UpdatePackage.Failure.launch {}
        let leftovers = try fm.contentsOfDirectory(atPath: failedRoot.path)
        precondition(leftovers.isEmpty, "A failed handoff must not leave a staging folder")
        for replace in [true, false] {
            let rejected = try download()
            do {
                try await rejected.open { url in
                    if replace {
                        try! bytes.write(to: url, options: .atomic)
                    } else {
                        try! Data("xyz".utf8).write(to: url)
                    }
                    return false
                }
                fatalError("Expected an open failure")
            } catch UpdatePackage.Failure.launch {}
            precondition(exists(rejected.url), "An open failure must preserve a replacement or in-place edit")
        }
        let beforeOpen = try download()
        try bytes.write(to: beforeOpen.url, options: .atomic)
        do {
            try await beforeOpen.open { _ in fatalError("Do not open a replacement") }
            fatalError("Expected verification failure")
        } catch UpdatePackage.Failure.invalidPackage {}
        precondition(exists(beforeOpen.url), "An identical replacement is still a different file")
        let cancelled = try download()
        try Data("xyz".utf8).write(to: cancelled.url)
        let attempt = Task { @MainActor in
            try await cancelled.open { _ in fatalError("A cancelled download must not open") }
        }
        attempt.cancel()
        do {
            try await attempt.value
            fatalError("Expected cancellation")
        } catch is CancellationError {}
        precondition(exists(cancelled.url), "Cancellation must preserve an edited file")
        func clean(_ version: UpdatePackage.Identity, busy: Bool = false) {
            UpdateImageCleanup.run(installed: version, temporaryDirectory: root) { file in
                precondition(file.resolvingSymlinksInPath() == pending.url.resolvingSymlinksInPath(),
                             "Only detach the opened download")
                if busy { throw CocoaError(.fileWriteUnknown) }
            }
        }
        clean(.init(version: "1.9.9", build: 27))
        clean(.init(version: "2.0.0", build: 26))
        precondition(exists(pending.url), "Only the installed target release can clean up")
        clean(installed, busy: true)
        precondition(exists(pending.url), "Keep a busy DMG for a later launch")
        clean(installed)
        precondition(!exists(pending.directory), "Remove the temporary DMG and its empty directory on retry")
        precondition(exists(manual) && exists(prepared.url), "Never touch manual downloads or unopened images")
        let edited = try download()
        try await edited.open { _ in true }
        var detached = false
        UpdateImageCleanup.run(installed: installed, temporaryDirectory: root) { file in
            precondition(file.resolvingSymlinksInPath() == edited.url.resolvingSymlinksInPath())
            try Data("xyz".utf8).write(to: file)
            detached = true
        }
        precondition(detached && exists(edited.url), "Check contents again after detaching, even at the same size")

        let replaced = try download()
        try await replaced.open { _ in true }
        try bytes.write(to: replaced.url, options: .atomic)
        let linked = try download()
        try await linked.open { _ in true }
        try fm.removeItem(at: linked.url)
        try fm.createSymbolicLink(at: linked.url, withDestinationURL: manual)
        let modified = try download()
        try await modified.open { _ in true }
        try Data("xyz".utf8).write(to: modified.url)
        let changedDuringOpen = try download()
        try await changedDuringOpen.open { url in
            do { try bytes.write(to: url, options: .atomic); return true } catch { return false }
        }
        clean(installed)
        precondition(exists(replaced.url) && exists(modified.url) && exists(linked.url) && exists(manual)
                     && exists(changedDuringOpen.url),
                     "A replacement, edited image or symlink is not the original download")

        let info: [String: Any] = ["images": [
            ["image-path": manual.path, "system-entities": [["mount-point": "/Volumes/Wakecup"]]],
            ["image-path": pending.url.path, "system-entities": [["dev-entry": "/dev/disk5"],
                                                                 ["mount-point": "/Volumes/Wakecup 1"]]]
        ]]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        let mount = try UpdateImageCleanup.mountPoint(for: pending.url, info: plist)
        precondition(mount == "/Volumes/Wakecup 1", "Match the source path even if volume names collide")
        let missing = try UpdateImageCleanup.mountPoint(for: prepared.url, info: plist)
        precondition(missing == nil, "An already ejected image needs only file cleanup")
        for entities in [[], [["mount-point": "/Volumes/A"], ["mount-point": "/Volumes/B"]]] {
            let ambiguous = try PropertyListSerialization.data(fromPropertyList: ["images": [
                ["image-path": manual.path, "system-entities": entities]
            ]], format: .xml, options: 0)
            do {
                _ = try UpdateImageCleanup.mountPoint(for: manual, info: ambiguous)
                fatalError("Do not guess which volume to eject")
            } catch {}
        }
        do {
            _ = try UpdateImageCleanup.mountPoint(for: manual, info: Data())
            fatalError("Missing mount information must not be interpreted as ejected")
        } catch {}
        print("PASS: exact update image, retry, manual downloads, file replacement, mount selection")
    }
}
