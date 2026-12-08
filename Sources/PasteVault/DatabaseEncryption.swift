import Foundation
import CryptoKit
import Security

// MARK: - DatabaseEncryption
// Provides AES-256-GCM encryption/decryption for clipboard content.
// The symmetric key is generated once and stored exclusively in the macOS Keychain
// under the app's service identifier, never written to disk in plaintext.

enum DatabaseEncryptionError: LocalizedError {
    case keychainReadFailed(OSStatus)
    case keychainWriteFailed(OSStatus)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed(let status): "Could not read the encryption key from the Keychain (status \(status))."
        case .keychainWriteFailed(let status): "Could not save the encryption key to the Keychain (status \(status))."
        case .encodingFailed: "Could not encrypt clipboard content."
        }
    }
}

final class DatabaseEncryption: @unchecked Sendable {
    private static let keychainService = "com.ritikbarnwal.pastevault"
    private static let keychainAccount = "db-encryption-key"

    /// Cached in-memory keys. Loaded once per process lifetime.
    private var _key: SymmetricKey?
    private var _hashKey: SymmetricKey?
    private let keyLock = NSLock()

    // MARK: - Key management

    /// Returns the current encryption key, generating and persisting it only if
    /// the Keychain reports that no key exists yet. Any other Keychain failure
    /// throws, so an existing key is never replaced (which would make every
    /// stored item unreadable).
    func key() throws -> SymmetricKey {
        keyLock.lock()
        defer { keyLock.unlock() }
        if let cached = _key { return cached }
        let k = try loadOrCreateKey()
        _key = k
        return k
    }

    /// Separate key, derived from the encryption key, used only for content hashes.
    private func hashKey() throws -> SymmetricKey {
        let base = try key()
        keyLock.lock()
        defer { keyLock.unlock() }
        if let cached = _hashKey { return cached }
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: base,
            info: Data("pastevault-content-hash".utf8),
            outputByteCount: 32
        )
        _hashKey = derived
        return derived
    }

    private func loadOrCreateKey() throws -> SymmetricKey {
        let (data, status) = keychainLoad()
        if let data {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound else {
            throw DatabaseEncryptionError.keychainReadFailed(status)
        }
        let newKey = SymmetricKey(size: .bits256)
        let raw = newKey.withUnsafeBytes { Data($0) }
        try keychainAdd(raw)
        return newKey
    }

    // MARK: - Encrypt / Decrypt

    /// Encrypts `plaintext` with AES-GCM and returns a Base64-encoded
    /// combined blob: 12-byte nonce || ciphertext || 16-byte tag.
    /// Throws instead of ever returning plaintext, so content is never
    /// written to disk unencrypted.
    func encrypt(_ plaintext: String) throws -> String {
        let sealed = try AES.GCM.seal(Data(plaintext.utf8), using: key())
        guard let combined = sealed.combined else { throw DatabaseEncryptionError.encodingFailed }
        return "enc:" + combined.base64EncodedString()
    }

    /// Decrypts a blob previously produced by `encrypt(_:)`.
    /// Returns the original string unchanged if it was not encrypted by us.
    func decrypt(_ blob: String) -> String {
        guard blob.hasPrefix("enc:") else { return blob }
        let b64 = String(blob.dropFirst(4))
        guard let combined = Data(base64Encoded: b64),
              let key = try? key() else { return blob }
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            let plain = try AES.GCM.open(box, using: key)
            return String(data: plain, encoding: .utf8) ?? blob
        } catch {
            return blob
        }
    }

    /// Keyed hash (HMAC-SHA256) of the plaintext, used to find duplicates
    /// without decrypting every row and without storing anything that reveals
    /// the content.
    func contentHash(_ plaintext: String) throws -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(plaintext.utf8), using: try hashKey())
        return Data(mac).base64EncodedString()
    }

    // MARK: - Keychain helpers

    /// Returns the stored key data, or nil plus the Keychain status on failure.
    private func keychainLoad() -> (data: Data?, status: OSStatus) {
        let query: [CFString: Any] = [
            kSecClass:       kSecClassGenericPassword,
            kSecAttrService: Self.keychainService as CFString,
            kSecAttrAccount: Self.keychainAccount as CFString,
            kSecReturnData:  true,
            kSecMatchLimit:  kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return (nil, status) }
        guard let data = result as? Data else { return (nil, errSecDecode) }
        return (data, errSecSuccess)
    }

    private func keychainAdd(_ data: Data) throws {
        let addQuery: [CFString: Any] = [
            kSecClass:            kSecClassGenericPassword,
            kSecAttrService:      Self.keychainService as CFString,
            kSecAttrAccount:      Self.keychainAccount as CFString,
            kSecValueData:        data,
            // Bound to this device; will NOT export in an unencrypted backup.
            kSecAttrAccessible:   kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else { throw DatabaseEncryptionError.keychainWriteFailed(status) }
    }
}
