import CoreServices
import Darwin
import Foundation

struct UpdateTransaction {
    static let prefix = ".Wakecup-update-"
    let current: URL
    let directory: URL
    var candidate: URL { directory.appendingPathComponent("Wakecup.app") }
    var manifest: URL { directory.appendingPathComponent(UpdatePackage.manifestName) }

    static func prepare(for current: URL) throws -> Self {
        let parent = current.deletingLastPathComponent()
        guard current.pathExtension == "app",
              (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else {
            throw UpdatePackage.Failure.location
        }
        var template = parent.appendingPathComponent(prefix + "XXXXXXXX").path.utf8CString
        let path = template.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let address = buffer.baseAddress, let created = mkdtemp(address) else { return nil }
            return String(cString: created)
        }
        guard let path else { throw UpdatePackage.Failure.location }
        return Self(current: current, directory: URL(fileURLWithPath: path, isDirectory: true))
    }

    func validateLocation() throws {
        let parent = current.deletingLastPathComponent()
        let staged = directory
        var info = stat()
        guard current.pathExtension == "app", staged.deletingLastPathComponent().path == parent.path,
              staged.lastPathComponent.hasPrefix(Self.prefix), Self.canonicalPath(staged) == staged.path,
              lstat(staged.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700,
              Self.directoryEntry(current) != nil, Self.directoryEntry(candidate) != nil else {
            throw UpdatePackage.Failure.location
        }
    }

    static func canonicalPath(_ url: URL) -> String? {
        guard let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    static func directoryEntry(_ url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    func checkLaunchPolicy() throws {
        guard try candidate.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else { return }
        let assessment = Process()
        assessment.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        assessment.arguments = ["--assess", "--type", "execute", candidate.path]
        assessment.standardOutput = FileHandle.nullDevice
        assessment.standardError = FileHandle.nullDevice
        try assessment.run()
        assessment.waitUntilExit()
        guard assessment.terminationReason == .exit else { throw UpdatePackage.Failure.launch }
        if assessment.terminationStatus == 3 { throw UpdatePackage.Failure.launchPolicy }
        guard assessment.terminationStatus == 0 else { throw UpdatePackage.Failure.launch }
    }

    func exchange() throws {
        guard renameatx_np(AT_FDCWD, current.path, AT_FDCWD, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdatePackage.Failure.replacement
        }
    }

    func removeStaging() { try? FileManager.default.removeItem(at: directory) }

    static func quarantine(_ file: URL, source: URL) throws {
        var file = file
        guard try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties == nil else { return }
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload,
            kLSQuarantineAgentNameKey as String: "Wakecup",
            kLSQuarantineTimeStampKey as String: Date(),
            kLSQuarantineDataURLKey as String: source
        ]
        try file.setResourceValues(values)
        guard try file.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
            throw UpdatePackage.Failure.invalidPackage
        }
    }
}
