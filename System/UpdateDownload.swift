import CoreServices
import Darwin
import Foundation

enum UpdateDownload {
    struct DiskImage: Sendable {
        let url: URL
        let directory: URL
        private let receipt: UpdateImageCleanup.Receipt

        init(moving file: URL, target: UpdatePackage.Identity, receipt: UpdateImageCleanup.Receipt,
             temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws {
            guard receipt.matches(file) else { throw UpdatePackage.Failure.invalidPackage }
            self.receipt = receipt
            directory = try UpdateImageCleanup.makeDirectory(for: target, in: temporaryDirectory)
            url = directory.appendingPathComponent(UpdatePackage.diskImageName(version: target.version))
            do {
                try FileManager.default.moveItem(at: file, to: url)
            } catch {
                // A failed move does not give us ownership of anything at the destination.
                removeEmptyDirectories()
                throw error
            }
        }

        @MainActor func open(using openImage: (URL) -> Bool) async throws {
            do {
                try Task.checkCancellation()
                try await Task.detached(priority: .utility) { try receipt.verify(url) }.value
                try Task.checkCancellation()
                guard receipt.matches(url) else { throw UpdatePackage.Failure.invalidPackage }
                guard openImage(url) else { throw UpdatePackage.Failure.launch }
                receipt.save(in: directory)
            } catch {
                await Task.detached(priority: .utility) { discard() }.value
                throw error
            }
        }

        fileprivate func discard() {
            try? receipt.removeIfVerified(url)
            removeEmptyDirectories()
        }

        private func removeEmptyDirectories() {
            rmdir(directory.path)
            rmdir(directory.deletingLastPathComponent().path)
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
        let (file, response) = try await session.download(from: source, delegate: DownloadLimit(package.dmg.bytes))
        let receipt = try UpdateImageCleanup.Receipt(file: file, asset: package.dmg)
        let image: DiskImage
        do {
            try validate(response)
            try package.dmg.verify(file)
            image = try DiskImage(moving: file, target: .init(version: package.version, build: package.build),
                                  receipt: receipt)
        } catch {
            // This may be an invalid HTTP body. Only discard the original URLSession temp file.
            if receipt.matches(file) { unlink(file.path) }
            throw error
        }
        do {
            try quarantine(image.url, source: source)
            return image
        } catch {
            image.discard()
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
