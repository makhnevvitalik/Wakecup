import Darwin
import Foundation

enum UpdatePreparation {
    static func prepare(_ release: AvailableRelease) async throws -> UpdateDownload.DiskImage {
        let bundle = Bundle.main
        guard geteuid() != 0, let identity = UpdatePackage.Identity(bundle: bundle),
              release.tag.hasPrefix("v"), UpdatePackage.isReleaseVersion(String(release.tag.dropFirst())) else {
            throw UpdatePackage.Failure.invalidApplication
        }
        let key = try UpdatePackage.signingKey(at: bundle.bundleURL.resolvingSymlinksInPath())
        let session = UpdateDownload.makeSession()
        defer { session.invalidateAndCancel() }
        let manifestURL = UpdatePackage.assetURL(tag: release.tag, name: UpdatePackage.manifestName)
        let (stream, response) = try await session.bytes(from: manifestURL)
        try UpdateDownload.validate(response)
        var envelope = Data()
        for try await byte in stream {
            guard envelope.count < UpdatePackage.manifestLimit else { throw UpdatePackage.Failure.invalidManifest }
            envelope.append(byte)
        }
        let package = try UpdatePackage.verified(envelope, key: key, releaseTag: release.tag, installed: identity)
        return try await UpdateDownload.diskImage(for: package, using: session)
    }
}
