import Darwin
import Foundation

enum UpdatePreparation {
    static func prepare(_ release: AvailableRelease, route: UpdateInstallationRoute) async throws -> PreparedUpdate {
        guard geteuid() != 0, let path = UpdateTransaction.canonicalPath(Bundle.main.bundleURL) else {
            throw UpdatePackage.Failure.location
        }
        let app = URL(fileURLWithPath: path, isDirectory: true)
        guard let bundle = Bundle(url: app), let identity = UpdatePackage.Identity(bundle: bundle),
              let executable = bundle.executableURL, release.tag.hasPrefix("v"),
              UpdatePackage.isReleaseVersion(String(release.tag.dropFirst())) else {
            throw UpdatePackage.Failure.invalidApplication
        }
        let key = try UpdatePackage.signingKey(at: app)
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
        if route == .diskImage {
            return .diskImage(try await UpdateDownload.diskImage(for: package, using: session))
        }

        let source = UpdatePackage.assetURL(tag: release.tag, name: package.name(extension: "zip"))
        let archive = try await UpdateDownload.asset(package.zip, at: source, using: session)
        defer { try? FileManager.default.removeItem(at: archive) }
        try UpdateTransaction.quarantine(archive, source: source)
        try Task.checkCancellation()
        let transaction = try UpdateTransaction.prepare(for: app)
        var handedToWorker = false
        defer { if !handedToWorker { transaction.removeStaging() } }
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        extract.arguments = ["-x", "-k", archive.path, transaction.directory.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        try Task.checkCancellation()
        guard extract.terminationStatus == 0 else { throw UpdatePackage.Failure.invalidPackage }
        try transaction.validateLocation()
        try UpdateTransaction.quarantine(transaction.candidate, source: source)
        try envelope.write(to: transaction.manifest, options: .atomic)
        // start owns cleanup from here until the handoff is accepted.
        handedToWorker = true
        return .replacement(try UpdateInstallerProcess.start(executable: executable, transaction: transaction))
    }
}
