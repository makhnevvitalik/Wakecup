import Foundation
import Security

@main struct UpdatePackageTests {
    static func main() throws {
        let privateKey = SecKeyCreateRandomKey([
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048
        ] as CFDictionary, nil)!
        let verifier = SecKeyCopyPublicKey(privateKey)!
        let package = Data("test update".utf8)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("update.dmg")
        try package.write(to: file)
        let checksum = try UpdatePackage.digest(file, expectedBytes: Int64(package.count))
        let identity = UpdatePackage.Identity(version: "1.1.0", build: 16)
        func manifest(version: String = "1.1.1", build: Int = 17, bytes: Int = 11, zipBytes: Int? = 11) -> Data {
            let zip = zipBytes.map { #","zip":{"bytes":\#($0),"sha256":"\#(checksum)"}"# } ?? ""
            return Data("""
                {"format":1,"version":"\(version)","build":\(build),
                "dmg":{"bytes":\(bytes),"sha256":"\(checksum)"}\(zip)}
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
        guard validated.build == 17 else { fatalError("Accepted a different build") }
        try validated.dmg.verify(file)
        let dmgOnlyEnvelope = try envelope(manifest(zipBytes: nil))
        guard let dmgOnly = try? verify(dmgOnlyEnvelope) else {
            fputs("FAIL: a valid signed manifest may omit zip\n", stderr)
            exit(1)
        }
        try dmgOnly.dmg.verify(file)
        let zipOnly = Data(#"{"format":1,"version":"1.1.1","build":17,"zip":{"bytes":11,"sha256":"\#(checksum)"}}"#.utf8)
        try reject { _ = try verify(envelope(zipOnly)) }
        try reject { _ = try verify(envelope(manifest(), delivered: manifest(build: 99))) }
        try reject { _ = try verify(envelope(manifest(build: 16))) }
        try reject { _ = try verify(envelope(manifest(version: "1.0.9")), tag: "v1.0.9") }
        try reject { _ = try verify(envelope(manifest()), tag: "v1.1.2") }
        try reject { _ = try verify(envelope(manifest(version: "1.2")), tag: "v1.2") }
        try reject { _ = try verify(envelope(manifest(bytes: 500_000_000))) }
        try reject { _ = try verify(envelope(manifest(zipBytes: 500_000_000))) }
        try reject { _ = try verify(envelope(manifest(bytes: 500_000_000, zipBytes: nil))) }
        try Data("bad update!".utf8).write(to: file)
        try reject { try validated.dmg.verify(file) }
        try reject { try dmgOnly.dmg.verify(file) }
        if let signedApp = CommandLine.arguments.dropFirst().first {
            _ = try UpdatePackage.signingKey(at: URL(fileURLWithPath: signedApp))
        }
        print("PASS: signed manifests with and without ZIP and DMG integrity")
    }

    private static func reject(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw NSError(domain: "UpdatePackageTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Accepted an invalid update"])
    }
}
