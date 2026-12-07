import CryptoKit
import Foundation
import Security

/// Der Ed25519-Schlüssel dieses Geräts, mit dem es sich beim Relay anmeldet
/// (docs/design.md, Abschnitt 4 und 5 im PiRC-Repo).
public struct DeviceKey: Sendable {
    let privateKey: Curve25519.Signing.PrivateKey

    public init() { privateKey = .init() }

    public init(rawRepresentation: Data) throws {
        privateKey = try .init(rawRepresentation: rawRepresentation)
    }

    public var rawRepresentation: Data { privateKey.rawRepresentation }

    /// Der rohe 32-Byte-Public-Key, wie das Relay ihn kennt.
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }

    /// Base64url ohne Padding, wie `pirc-relay list` und die Web-App ihn zeigen.
    public var publicKeyText: String { publicKey.base64URL }

    /// Signatur für Auth: über "pirc-auth-v1alpha1\0" gefolgt von der Nonce.
    func signChallenge(_ nonce: Data) throws -> Data {
        var signed = Data("pirc-auth-v1alpha1".utf8)
        signed.append(0)
        signed.append(nonce)
        return try privateKey.signature(for: signed)
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Wo die App ihre Geheimnisse ablegt. In Tests ein Wörterbuch, in der App
/// die Keychain.
public protocol SecretStore: Sendable {
    func read(_ name: String) throws -> Data?
    func write(_ name: String, _ value: Data) throws
    func delete(_ name: String) throws
}

public struct KeychainError: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "unbekannt"
        return "Keychain-Fehler \(status): \(text)"
    }
}

/// Generische Passwörter in der Keychain, nur auf diesem Gerät und erst
/// nach dem ersten Entsperren lesbar, nicht im Backup.
public struct KeychainStore: SecretStore {
    let service: String

    public init(service: String = "de.simonchrz.pi-ios") {
        self.service = service
    }

    private func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
    }

    public func read(_ name: String) throws -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return out as? Data
    }

    public func write(_ name: String, _ value: Data) throws {
        let attrs: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query(name) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(name).merging(attrs) { $1 }
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
            return
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Für Tests und Previews.
public final class MemoryStore: SecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func read(_ name: String) throws -> Data? { lock.withLock { values[name] } }
    public func write(_ name: String, _ value: Data) throws { lock.withLock { values[name] = value } }
    public func delete(_ name: String) throws { lock.withLock { values[name] = nil } }
}
