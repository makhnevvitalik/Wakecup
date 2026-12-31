import Darwin
import Foundation

/// Only successfully opened downloads persist their receipt. It contains no paths.
enum UpdateImageCleanup {
    static func isInstalled(at app: URL) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        let locations = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return locations.contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    struct Receipt: Codable, Sendable {
        fileprivate static let name = ".opened"
        let device: dev_t
        let inode: ino_t
        let asset: UpdatePackage.Asset

        init(file: URL, asset: UpdatePackage.Asset) throws {
            let info = try Self.fileInfo(file)
            device = info.st_dev
            inode = info.st_ino
            self.asset = asset
        }

        func save(in directory: URL) {
            // Failure to record cleanup must not interrupt an installation already opened by Finder.
            try? JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.name), options: .atomic)
        }

        static func load(from directory: URL) -> Receipt? {
            let marker = directory.appendingPathComponent(name)
            guard let info = try? fileInfo(marker), info.st_size <= 4096,
                  let data = try? Data(contentsOf: marker) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }

        private static func fileInfo(_ file: URL) throws -> stat {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == geteuid(), info.st_nlink == 1 else { throw UpdatePackage.Failure.invalidPackage }
            return info
        }

        func matches(_ file: URL) -> Bool {
            guard let info = try? Self.fileInfo(file) else { return false }
            return info.st_dev == device && info.st_ino == inode
        }

        func verify(_ file: URL) throws {
            let directory = file.deletingLastPathComponent()
            guard privateDirectory(directory.deletingLastPathComponent()), privateDirectory(directory),
                  matches(file) else { throw UpdatePackage.Failure.invalidPackage }
            try asset.verify(file)
            guard matches(file) else { throw UpdatePackage.Failure.invalidPackage }
        }

        func removeIfVerified(_ file: URL) throws {
            // Ejection can take time. Even an unchanged inode and size do not prove the bytes are unchanged.
            try verify(file)
            guard unlink(file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func folder(_ target: UpdatePackage.Identity, in temporaryDirectory: URL) -> URL {
        temporaryDirectory.appendingPathComponent("local.wakecup-\(target.version)-\(target.build)", isDirectory: true)
    }

    private static func privateDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    static func makeDirectory(for target: UpdatePackage.Identity, in temporaryDirectory: URL) throws -> URL {
        let parent = folder(target, in: temporaryDirectory)
        guard mkdir(parent.path, 0o700) == 0 || (errno == EEXIST && privateDirectory(parent)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let directory = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return directory
    }

    static func run(installed: UpdatePackage.Identity, temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                    detach: (URL) throws -> Void = detachIfMounted) {
        let parent = folder(installed, in: temporaryDirectory)
        guard privateDirectory(parent),
              let entries = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)
        else { return }
        for directory in entries where UUID(uuidString: directory.lastPathComponent) != nil && privateDirectory(directory) {
            let file = directory.appendingPathComponent(UpdatePackage.diskImageName(version: installed.version))
            guard let receipt = Receipt.load(from: directory) else { continue }
            do {
                try receipt.verify(file)
                try detach(file)
                try receipt.removeIfVerified(file)
                unlink(directory.appendingPathComponent(Receipt.name).path)
                rmdir(directory.path)
            } catch {
                // In use, unavailable or unverifiable. Retry on the next launch without forcing ejection.
                continue
            }
        }
        rmdir(parent.path)
    }

    static func mountPoint(for file: URL, info: Data) throws -> String? {
        let plist = try PropertyListSerialization.propertyList(from: info, format: nil)
        guard let images = (plist as? [String: Any])?["images"] as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let path = file.resolvingSymlinksInPath().path
        var mount: String?
        for image in images {
            guard let source = image["image-path"] as? String else { throw CocoaError(.fileReadCorruptFile) }
            guard URL(fileURLWithPath: source).resolvingSymlinksInPath().path == path else { continue }
            guard mount == nil, let entities = image["system-entities"] as? [[String: Any]] else {
                throw CocoaError(.fileReadUnknown)
            }
            let points = entities.compactMap { $0["mount-point"] as? String }
            guard points.count == 1, points[0].hasPrefix("/") else { throw CocoaError(.fileReadUnknown) }
            mount = points[0]
        }
        return mount
    }

    private static func detachIfMounted(_ file: URL) throws {
        if let mount = try mountPoint(for: file, info: hdiutil(["info", "-plist"])) {
            _ = try hdiutil(["detach", "-quiet", mount])
            guard try mountPoint(for: file, info: hdiutil(["info", "-plist"])) == nil else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    private static func hdiutil(_ arguments: [String]) throws -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        task.arguments = arguments
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return data
    }
}
