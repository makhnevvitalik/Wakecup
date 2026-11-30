import Foundation
import Security

@main struct UpdatePackageTests {
    static func main() throws {
        let privateKey = SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
        ] as CFDictionary, nil)!
        let verifier = SecKeyCopyPublicKey(privateKey)!
        let package = Data("test update".utf8)
        let temporaryPath = UpdateTransaction.canonicalPath(FileManager.default.temporaryDirectory)!
        let root = URL(fileURLWithPath: temporaryPath, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("update.zip")
        try package.write(to: file)
        let checksum = try UpdatePackage.digest(file, expectedBytes: Int64(package.count))
        let identity = UpdatePackage.Identity(version: "1.1.0", build: 16)
        func manifest(version: String = "1.1.1", build: Int = 17, bytes: Int = 11) -> Data {
            Data("""
                {"format":1,"version":"\(version)","build":\(build),"zip":{"bytes":\(bytes),"sha256":"\(checksum)"},
                "dmg":{"bytes":\(bytes),"sha256":"\(checksum)"}}
                """.utf8)
        }
        func envelope(_ payload: Data, delivered: Data? = nil) throws -> Data {
            let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, nil)! as Data
            return try JSONSerialization.data(withJSONObject: [
                "manifest": (delivered ?? payload).base64EncodedString(), "signature": signature.base64EncodedString()
            ])
        }
        func verify(_ data: Data, tag: String = "v1.1.1") throws -> UpdatePackage {
            try UpdatePackage.verified(data, key: verifier, releaseTag: tag, installed: identity)
        }
        let validated = try verify(envelope(manifest()))
        guard validated.identity.build == 17 else { fatalError("Accepted a different build") }
        try validated.zip.verify(file)
        try validated.dmg.verify(file)
        try reject { _ = try verify(envelope(manifest(), delivered: manifest(build: 99))) }
        try reject { _ = try verify(envelope(manifest(build: 16))) }
        try reject { _ = try verify(envelope(manifest(version: "1.0.9")), tag: "v1.0.9") }
        try reject { _ = try verify(envelope(manifest()), tag: "v1.1.2") }
        try reject { _ = try verify(envelope(manifest(bytes: 500_000_000))) }
        try Data("bad update!".utf8).write(to: file)
        try reject { try validated.zip.verify(file) }
        try reject { try validated.dmg.verify(file) }
        let current = root.appendingPathComponent("Wakecup.app", isDirectory: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
        let transaction = try UpdateTransaction.prepare(for: current)
        try FileManager.default.createDirectory(at: transaction.candidate, withIntermediateDirectories: false)
        try UpdateTransaction.quarantine(transaction.candidate, source: URL(string: "https://github.com")!)
        let original = UpdateTransaction.directoryEntry(current)
        let replacement = UpdateTransaction.directoryEntry(transaction.candidate)
        try transaction.validateLocation()
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: current)
        guard UpdateTransaction.canonicalPath(alias) == current.path else { fatalError("App paths must compare by real path") }
        try transaction.exchange()
        guard UpdateTransaction.directoryEntry(current) == replacement,
              UpdateTransaction.directoryEntry(transaction.candidate) == original,
              try current.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
            fatalError("The exchange did not retain the old app and the quarantine marker")
        }
        try transaction.exchange()
        guard UpdateTransaction.directoryEntry(current) == original else { fatalError("The rollback lost the original app") }
        try FileManager.default.removeItem(at: transaction.candidate)
        try FileManager.default.createSymbolicLink(at: transaction.candidate, withDestinationURL: current)
        try reject { try transaction.validateLocation() }
        if let signedApp = CommandLine.arguments.dropFirst().first {
            _ = try UpdatePackage.signingKey(at: URL(fileURLWithPath: signedApp))
        }
        print("PASS: signed manifest, package integrity, atomic exchange, quarantine and rollback")
    }

    private static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw NSError(domain: "UpdatePackageTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accepted an invalid update"])
    }
}
