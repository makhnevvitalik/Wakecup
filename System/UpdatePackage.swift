import CryptoKit
import Foundation
import Security
import Darwin

struct UpdatePackage: Decodable {
    static let manifestName = "Wakecup-update.json"
    static let manifestLimit = 16_384
    static let signer = "5a060a3bffbaf8e156e523d180bf68fb3db98367a2d86d76557345edef9d657e"
    static let bundleIdentifier = "local.wakecup"

    struct Identity: Equatable {
        let version: String
        let build: Int

        init(version: String, build: Int) {
            self.version = version
            self.build = build
        }

        init?(bundle: Bundle) {
            guard bundle.bundleIdentifier == UpdatePackage.bundleIdentifier,
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  UpdatePackage.isReleaseVersion(version),
                  let number = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let build = Int(number), build > 0 else { return nil }
            self.init(version: version, build: build)
        }
    }

    struct Asset: Decodable {
        let bytes: Int64
        let sha256: String

        fileprivate var isValid: Bool {
            (1...100_000_000).contains(bytes) && sha256.utf8.count == 64
                && sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        func verify(_ file: URL) throws {
            guard try UpdatePackage.digest(file, expectedBytes: bytes) == sha256 else { throw Failure.invalidPackage }
        }
    }

    enum Failure: Error { case invalidManifest, invalidPackage, invalidApplication, location, replacement, launchPolicy, launch }

    let format: Int
    let version: String
    let build: Int
    let zip: Asset
    let dmg: Asset
    var identity: Identity { Identity(version: version, build: build) }
    var releaseTag: String { "v" + version }

    static func isReleaseVersion(_ value: String) -> Bool {
        value.split(separator: ".", omittingEmptySubsequences: false).count == 3
            && AppVersion(value) != nil && value.utf8.allSatisfy { (48...57).contains($0) || $0 == 46 }
    }

    static func assetURL(tag: String, name: String) -> URL {
        URL(string: "https://github.com/makhnevvitalik/Wakecup/releases/download/")!
            .appendingPathComponent(tag).appendingPathComponent(name)
    }

    func name(extension pathExtension: String) -> String { "Wakecup-\(version)-universal.\(pathExtension)" }

    private struct Envelope: Decodable { let manifest: Data; let signature: Data }

    static func verified(_ data: Data, key: SecKey, releaseTag: String, installed: Identity) throws -> Self {
        guard data.count <= manifestLimit, let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    envelope.manifest as CFData, envelope.signature as CFData, nil),
              let package = try? JSONDecoder().decode(Self.self, from: envelope.manifest), package.format == 1,
              isReleaseVersion(package.version), package.releaseTag == releaseTag,
              let updateVersion = AppVersion(package.version), let installedVersion = AppVersion(installed.version),
              updateVersion > installedVersion, package.build > installed.build,
              package.zip.isValid, package.dmg.isValid else { throw Failure.invalidManifest }
        return package
    }

    static func digest(_ file: URL, expectedBytes: Int64) throws -> String {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalidPackage }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == expectedBytes else {
            throw Failure.invalidPackage
        }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            bytes += Int64(chunk.count)
            guard bytes <= expectedBytes else { throw Failure.invalidPackage }
            hash.update(data: chunk)
        }
        guard bytes == expectedBytes else { throw Failure.invalidPackage }
        return hex(hash.finalize())
    }

    // Pin the actual release certificate independently of local Keychain trust settings.
    static func signingKey(at app: URL) throws -> SecKey {
        var code: SecStaticCode?, requirement: SecRequirement?, details: CFDictionary?
        let rule = "identifier \"local.wakecup\" and certificate leaf = H\"83DEFBD5CC931816072976562C3FDF2D2CE64085\""
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details) == errSecSuccess,
              let information = details as? [String: Any],
              let certificate = (information[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
              hex(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)) == signer,
              let key = SecCertificateCopyKey(certificate) else { throw Failure.invalidApplication }
        return key
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
