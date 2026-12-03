import CoreServices
import Darwin
import Foundation

enum UpdateDownload {
    struct DiskImage: Sendable {
        let url: URL
        let directory: URL

        func open(using openImage: (URL) -> Bool) throws {
            do {
                try Task.checkCancellation()
                guard openImage(url) else { throw UpdatePackage.Failure.launch }
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }
    }

    static func prepare(releaseTag: String, installedBundle: Bundle) async throws -> DiskImage {
        guard geteuid() != 0, let identity = UpdatePackage.Identity(bundle: installedBundle),
              AppVersion(releaseTag: releaseTag) != nil else {
            throw UpdatePackage.Failure.invalidApplication
        }
        let key = try UpdatePackage.signingKey(at: installedBundle.bundleURL.resolvingSymlinksInPath())
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let manifestURL = UpdatePackage.assetURL(tag: releaseTag, name: UpdatePackage.manifestName)
        let (stream, response) = try await session.bytes(from: manifestURL)
        try validate(response)
        var envelope = Data()
        for try await byte in stream {
            guard envelope.count < UpdatePackage.manifestLimit else { throw UpdatePackage.Failure.invalidManifest }
            envelope.append(byte)
        }
        let package = try UpdatePackage.verified(envelope, key: key, releaseTag: releaseTag, installed: identity)
        return try await diskImage(for: package, using: session)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }

    private static func diskImage(for package: UpdatePackage, using session: URLSession) async throws -> DiskImage {
        let name = UpdatePackage.diskImageName(version: package.version)
        let source = UpdatePackage.assetURL(tag: package.releaseTag, name: name)
        let file = try await asset(package.dmg, at: source, using: session)
        defer { try? FileManager.default.removeItem(at: file) }
        let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        let folder = downloads.appendingPathComponent("Wakecup-\(package.version)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let image = folder.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: file, to: image)
            try quarantine(image, source: source)
            return DiskImage(url: image, directory: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func quarantine(_ file: URL, source: URL) throws {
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

    private static func asset(_ asset: UpdatePackage.Asset, at source: URL,
                              using session: URLSession) async throws -> URL {
        let (file, response) = try await session.download(from: source, delegate: DownloadLimit(asset.bytes))
        do {
            try validate(response)
            try asset.verify(file)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, url.scheme == "https", let host = url.host?.lowercased(),
              host == "github.com" || host.hasSuffix(".githubusercontent.com") else {
            throw URLError(.badServerResponse)
        }
    }
}

private final class DownloadLimit: NSObject, URLSessionDownloadDelegate, Sendable {
    private let bytes: Int64
    init(_ bytes: Int64) { self.bytes = bytes }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > bytes || totalBytesExpectedToWrite > bytes { downloadTask.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
