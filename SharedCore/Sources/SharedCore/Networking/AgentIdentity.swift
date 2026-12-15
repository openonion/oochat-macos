import CryptoKit
import Foundation
import Security

public protocol AgentSigner: Sendable {
    var address: String { get }
    func sign(_ message: Data) throws -> String
}

/// Ed25519 identity, compatible with the React SDK's raw 32-byte private seed.
public struct AgentIdentity: AgentSigner {
    private let key: Curve25519.Signing.PrivateKey
    public init() { key = Curve25519.Signing.PrivateKey() }
    public init(privateKey: Data) throws {
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: privateKey)
    }
    public var address: String { "0x" + key.publicKey.rawRepresentation.hex }
    public func sign(_ message: Data) throws -> String { try key.signature(for: message).hex }
    var privateKey: Data { key.rawRepresentation }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Decodes a hex string such as "0aff". Returns nil if it is not valid hex.
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}

public enum AgentIdentityError: Error, Sendable, Equatable {
    /// The pasted text is not an exported identity.
    case invalidExportFormat
}

// MARK: - Export / import (F15CCAKE-19)

extension AgentIdentity {
    /// Prefix that marks a piece of text as an exported OOChat identity.
    public static let exportPrefix = "oo-identity:"

    /// The identity as text the user can copy to another device.
    /// This contains the private key, so it must be treated like a password.
    public func exportString() -> String {
        Self.exportPrefix + privateKey.hex
    }

    /// Recreates an identity from text produced by `exportString()`.
    public init(exportString: String) throws {
        let text = exportString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.exportPrefix) else { throw AgentIdentityError.invalidExportFormat }
        let hex = String(text.dropFirst(Self.exportPrefix.count))
        guard hex.count == 64, let data = Data(hex: hex) else {
            throw AgentIdentityError.invalidExportFormat
        }
        try self.init(privateKey: data)
    }
}

/// Persist a stable identity instead of generating a new address on every launch.
/// Each app has its own Keychain scope unless Keychain Sharing is configured.
public struct KeychainIdentityStore: Sendable {
    public let service: String
    public let account: String
    public init(service: String, account: String = "agent-identity") {
        self.service = service
        self.account = account
    }
    public func loadOrCreate() throws -> AgentIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return try AgentIdentity(privateKey: data)
        }
        guard status == errSecItemNotFound else { throw AgentSessionError.keychain(status) }
        let identity = AgentIdentity()
        var item = query
        item[kSecValueData as String] = identity.privateKey
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        // Another caller may have created the identity between lookup and insertion.
        if added == errSecDuplicateItem { return try loadOrCreate() }
        guard added == errSecSuccess else { throw AgentSessionError.keychain(added) }
        return identity
    }

    /// Replaces the saved identity, e.g. after importing one from another device.
    /// Keeps the same Keychain protection as `loadOrCreate()` (this device only).
    public func replace(with identity: AgentIdentity) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let deleted = SecItemDelete(query as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
            throw AgentSessionError.keychain(deleted)
        }
        var item = query
        item[kSecValueData as String] = identity.privateKey
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw AgentSessionError.keychain(added) }
    }
}
