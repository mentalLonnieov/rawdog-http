import CryptoKit
import Foundation
import Security

/// A small piece of data kept outside the app's files: the key that encrypts secret variable values.
public protocol SecretStore: Sendable {
    /// The stored data, `nil` when nothing is stored. Throws when the store can't be read (the user
    /// denied access to the Keychain, for example), which is not the same as nothing stored.
    func load() throws -> Data?
    func save(_ data: Data) throws
    /// Removes the stored data; nothing stored is not an error.
    func delete() throws
}

public struct KeychainError: Error, LocalizedError, Equatable, Sendable {
    public let status: OSStatus

    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return "Keychain: \(message)"
    }
}

/// One generic password item in the login Keychain.
public struct KeychainSecretStore: SecretStore {
    public static let defaultService = "local.personal.rawdog-http"
    /// The item holding the key that encrypts secret variable values.
    public static let keyAccount = "environment-secrets-key"
    /// The item where an earlier version kept the secret values themselves; moved into the file.
    public static let legacyValuesAccount = "environment-secrets"

    public let service: String
    public let account: String
    public let label: String

    public init(
        service: String = Self.defaultService,
        account: String = Self.keyAccount,
        label: String = "Rawdog HTTP: secret variables key"
    ) {
        self.service = service
        self.account = account
        self.label = label
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data ?? Data()
        case errSecItemNotFound: return nil
        default: throw KeychainError(status: status)
        }
    }

    public func save(_ data: Data) throws {
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = label
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// A store in memory, for tests and previews. `failure`, when set, is thrown by every call.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var error: (any Error)?

    public init(data: Data? = nil) {
        self.data = data
    }

    public var storedData: Data? {
        lock.withLock { data }
    }

    public var failure: (any Error)? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    public func load() throws -> Data? {
        try lock.withLock {
            if let error { throw error }
            return data
        }
    }

    public func save(_ newData: Data) throws {
        try lock.withLock {
            if let error { throw error }
            data = newData
        }
    }

    public func delete() throws {
        try lock.withLock {
            if let error { throw error }
            data = nil
        }
    }
}

/// Whether the values of secret variables can be read.
public enum SecretKeyStatus: Equatable, Sendable {
    /// Every secret value could be decrypted (or there is none yet).
    case ready
    /// The Keychain item with the key couldn't be read, so `count` encrypted values stay locked and
    /// the key is left untouched.
    case keychainUnavailable(count: Int)
    /// `count` values were encrypted with a key that isn't in the Keychain: import that key to read
    /// them, or reset the key to drop them.
    case locked(count: Int)
}

public enum SecretKeyError: Error, LocalizedError, Equatable, Sendable {
    case malformed
    case doesNotMatch
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .malformed: "That isn't a Rawdog HTTP key. It starts with “\(EnvironmentSecretVault.keyPrefix)”."
        case .doesNotMatch: "That key doesn't decrypt the locked secret values."
        case .unavailable(let reason): "The key can't be used: \(reason)"
        }
    }
}

/// Encrypts the values of secret environment variables in `environments.json`, as Postman's vault
/// does: each value is sealed with AES-GCM under one 256-bit key, and only that key is kept in the
/// Keychain (`SecretStore`). The data folder then holds everything, and moves to another Mac together
/// with the exported key.
///
/// A sealed value is bound to its variable's id, so it can't be pasted into another variable. A value
/// that can't be opened (wrong key, or no access to the Keychain) is kept as it is in the file and shows
/// up empty until the right key is imported. A plaintext secret value in the file, left by an older
/// version or written while no key could be saved, is sealed on the next save.
final class EnvironmentSecretVault: @unchecked Sendable {
    static let sealedPrefix = "rawdog-sealed:v1:"
    static let keyPrefix = "rawdog-key:v1:"
    // A normal Keychain item is 32 bytes. During rotation it holds the new key followed by the
    // previous one, so either version of environments.json can be read after an interruption.
    private static let keySize = 32

    private let keyStore: any SecretStore
    /// Where the previous version kept the values themselves (one JSON object keyed by variable id).
    private let legacyStore: (any SecretStore)?
    private let lock = NSLock()

    private var key: SymmetricKey?
    private var previousKey: SymmetricKey?
    /// The key couldn't be read at launch. It is then never replaced in this session, so the values it
    /// sealed can't end up under a new key nobody has.
    private var keychainUnreadable = false
    /// Sealed values the current key can't open, by variable id; written back unchanged.
    private var locked: [UUID: String] = [:]
    /// The last sealed form of each value, so an unchanged value keeps its bytes in the file.
    private var sealedCache: [UUID: (plain: String, sealed: String)] = [:]
    /// The legacy item was read; delete it once every value it held is sealed in the file.
    private var pendingLegacyValues: [UUID: String] = [:]

    init(keyStore: any SecretStore, legacyStore: (any SecretStore)? = nil) {
        self.keyStore = keyStore
        self.legacyStore = legacyStore
    }

    /// A short hash of the key, to tell whether the user saved this key; `nil` while there is none.
    var keyFingerprint: String? {
        lock.withLock { key.map { Self.fingerprint(of: $0.withUnsafeBytes { Data($0) }) } }
    }

    static func fingerprint(of keyData: Data) -> String {
        SHA256.hash(data: keyData).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The key bytes in an exported key, with or without its prefix and surrounding whitespace.
    static func parseKey(_ text: String) -> Data? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix(keyPrefix) { body.removeFirst(keyPrefix.count) }
        guard let data = Data(base64Encoded: body), data.count == 32 else { return nil }
        return data
    }

    var status: SecretKeyStatus {
        lock.withLock {
            if keychainUnreadable { return .keychainUnavailable(count: locked.count) }
            return locked.isEmpty ? .ready : .locked(count: locked.count)
        }
    }

    var hasPendingKeyChange: Bool { lock.withLock { previousKey != nil } }

    /// Decrypts the secret values read from the file.
    /// - Returns: the environments, and whether the file should be written again (it holds plaintext
    ///   secrets, or values were taken over from the legacy Keychain item).
    func load(_ environments: [APIEnvironment]) -> (environments: [APIEnvironment], needsRewrite: Bool) {
        lock.withLock {
            key = nil
            previousKey = nil
            keychainUnreadable = false
            locked = [:]
            sealedCache = [:]
            pendingLegacyValues = [:]
            do {
                if let data = try keyStore.load() {
                    switch data.count {
                    case Self.keySize:
                        key = SymmetricKey(data: data)
                    case Self.keySize * 2:
                        key = SymmetricKey(data: data.prefix(Self.keySize))
                        previousKey = SymmetricKey(data: data.suffix(Self.keySize))
                    default:
                        keychainUnreadable = true
                    }
                }
            } catch {
                keychainUnreadable = true
            }

            var legacyValues: [String: String] = [:]
            if !keychainUnreadable, let legacyStore, let data = try? legacyStore.load(),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
                legacyValues = decoded
                let recoverable = environments.flatMap(\.variables).filter(\.isSecret)
                for variable in recoverable {
                    pendingLegacyValues[variable.id] = decoded[variable.id.uuidString]
                }
                if pendingLegacyValues.count != decoded.count { pendingLegacyValues = [:] }
            }

            var needsRewrite = !pendingLegacyValues.isEmpty || previousKey != nil
            var result = environments
            for e in result.indices {
                for v in result[e].variables.indices {
                    let variable = result[e].variables[v]
                    if variable.value.hasPrefix(Self.sealedPrefix) {
                        if let key, let plain = Self.open(variable.value, id: variable.id, key: key) {
                            result[e].variables[v].value = plain
                            sealedCache[variable.id] = (plain, variable.value)
                        } else if let previousKey, let plain = Self.open(variable.value, id: variable.id, key: previousKey) {
                            result[e].variables[v].value = plain
                        } else {
                            locked[variable.id] = variable.value
                            result[e].variables[v].value = ""
                        }
                    } else if variable.isSecret {
                        if variable.value.isEmpty, let value = legacyValues[variable.id.uuidString] {
                            result[e].variables[v].value = value
                        }
                        if !result[e].variables[v].value.isEmpty { needsRewrite = true }
                    }
                }
            }
            return (result, needsRewrite)
        }
    }

    /// The environments as they are written to the file, with secret values sealed. Without a key
    /// (none could be saved) they stay in plaintext rather than being lost.
    func prepareForDisk(_ environments: [APIEnvironment]) throws -> [APIEnvironment] {
        try lock.withLock {
            let hasSecrets = environments.contains { $0.variables.contains { $0.isSecret && !$0.value.isEmpty } }
            if key == nil, hasSecrets, !keychainUnreadable { key = try? makeKey() }

            var result = environments
            for e in result.indices {
                for v in result[e].variables.indices {
                    let variable = result[e].variables[v]
                    if variable.value.isEmpty {
                        if let sealed = locked[variable.id] { result[e].variables[v].value = sealed }
                        continue
                    }
                    guard variable.isSecret else { continue }
                    if let cached = sealedCache[variable.id], cached.plain == variable.value {
                        result[e].variables[v].value = cached.sealed
                    } else if let key {
                        let sealed = try Self.sealValue(variable, using: key)
                        sealedCache[variable.id] = (variable.value, sealed)
                        result[e].variables[v].value = sealed
                    }
                }
            }
            return result
        }
    }

    /// Called after the file was written: the legacy Keychain item is no longer needed once the values
    /// it held are sealed in the file.
    func didWriteToDisk(_ environments: [APIEnvironment]) {
        lock.withLock {
            var stillLocked: [UUID: String] = [:]
            var stillSealed: [UUID: (plain: String, sealed: String)] = [:]
            for environment in environments {
                for variable in environment.variables {
                    if variable.value.isEmpty {
                        stillLocked[variable.id] = locked[variable.id]
                    } else if variable.isSecret, sealedCache[variable.id]?.plain == variable.value {
                        stillSealed[variable.id] = sealedCache[variable.id]
                    }
                }
            }
            locked = stillLocked
            sealedCache = stillSealed
            retirePreviousKey()
            guard let legacyStore, !pendingLegacyValues.isEmpty,
                  pendingLegacyValues.allSatisfy({ sealedCache[$0.key]?.plain == $0.value }) else { return }
            if (try? legacyStore.delete()) != nil { pendingLegacyValues = [:] }
        }
    }

    /// The key as text to keep somewhere safe; makes one when there's none yet.
    func exportKey() throws -> String {
        try lock.withLock {
            if keychainUnreadable { throw SecretKeyError.unavailable("the Keychain item couldn't be read") }
            let key = try self.key ?? makeKey()
            return Self.keyPrefix + key.withUnsafeBytes { Data($0) }.base64EncodedString()
        }
    }

    func importKey(
        _ text: String,
        environments: [APIEnvironment],
        write: ([APIEnvironment]) throws -> Void
    ) throws -> [UUID: String] {
        try lock.withLock {
            guard let data = Self.parseKey(text) else { throw SecretKeyError.malformed }
            let newKey = SymmetricKey(data: data)

            var unlocked: [UUID: String] = [:]
            for (id, sealed) in locked {
                if let plain = Self.open(sealed, id: id, key: newKey) { unlocked[id] = plain }
            }
            guard locked.isEmpty || !unlocked.isEmpty else { throw SecretKeyError.doesNotMatch }

            try rotate(to: newKey, environments: environments.fillingSecretValues(unlocked), keepLocked: true, write: write)
            return unlocked
        }
    }

    func resetKey(environments: [APIEnvironment], write: ([APIEnvironment]) throws -> Void) throws {
        try lock.withLock {
            try rotate(to: SymmetricKey(size: .bits256), environments: environments, keepLocked: false, write: write)
        }
    }

    private func rotate(
        to newKey: SymmetricKey,
        environments: [APIEnvironment],
        keepLocked: Bool,
        write: ([APIEnvironment]) throws -> Void
    ) throws {
        guard previousKey == nil else {
            throw SecretKeyError.unavailable("the previous key change still needs to be saved")
        }
        // Even if access was denied at launch, keep the Keychain's current key when access returns.
        let storedKey = try keyStore.load()
        if let storedKey, storedKey.count != Self.keySize {
            throw SecretKeyError.unavailable("the stored key cannot be replaced safely")
        }
        let oldData = key?.withUnsafeBytes { Data($0) } ?? storedKey
        var prepared = environments
        var remainingLocked: [UUID: String] = [:]
        var newCache: [UUID: (plain: String, sealed: String)] = [:]
        for e in prepared.indices {
            for v in prepared[e].variables.indices {
                let variable = prepared[e].variables[v]
                if variable.value.isEmpty, keepLocked, let encrypted = locked[variable.id] {
                    prepared[e].variables[v].value = encrypted
                    remainingLocked[variable.id] = encrypted
                } else if !variable.value.isEmpty, variable.isSecret {
                    let sealed = try Self.sealValue(variable, using: newKey)
                    prepared[e].variables[v].value = sealed
                    newCache[variable.id] = (variable.value, sealed)
                }
            }
        }

        let newData = newKey.withUnsafeBytes { Data($0) }
        try keyStore.save(newData + (oldData ?? Data()))
        do {
            try write(prepared)
        } catch {
            // If restoring the entry also fails, the staged entry still unlocks the old file.
            if let oldData { try? keyStore.save(oldData) } else { try? keyStore.delete() }
            throw error
        }
        key = newKey
        previousKey = oldData.map { SymmetricKey(data: $0) }
        keychainUnreadable = false
        locked = remainingLocked
        sealedCache = newCache
        retirePreviousKey()
    }

    private func retirePreviousKey() {
        guard previousKey != nil, let key else { return }
        if (try? keyStore.save(key.withUnsafeBytes { Data($0) })) != nil { previousKey = nil }
    }

    /// A new random key, saved to the store. Call with `lock` held.
    private func makeKey() throws -> SymmetricKey {
        let newKey = SymmetricKey(size: .bits256)
        try keyStore.save(newKey.withUnsafeBytes { Data($0) })
        key = newKey
        return newKey
    }

    private static func authenticatedData(for id: UUID) -> Data {
        withUnsafeBytes(of: id.uuid) { Data($0) }
    }

    private static func sealValue(_ variable: EnvironmentVariable, using key: SymmetricKey) throws -> String {
        guard let value = seal(variable.value, id: variable.id, key: key) else {
            throw SecretKeyError.unavailable("a secret value could not be encrypted")
        }
        return value
    }

    static func seal(_ value: String, id: UUID, key: SymmetricKey) -> String? {
        guard let box = try? AES.GCM.seal(Data(value.utf8), using: key, authenticating: authenticatedData(for: id)),
              let combined = box.combined else { return nil }
        return sealedPrefix + combined.base64EncodedString()
    }

    static func open(_ sealed: String, id: UUID, key: SymmetricKey) -> String? {
        guard sealed.hasPrefix(sealedPrefix),
              let data = Data(base64Encoded: String(sealed.dropFirst(sealedPrefix.count))),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key, authenticating: authenticatedData(for: id)) else { return nil }
        return String(data: plain, encoding: .utf8)
    }
}

public extension Array where Element == APIEnvironment {
    /// Puts unlocked secret values back into the variables they belong to, where the value is empty.
    func fillingSecretValues(_ values: [UUID: String]) -> [APIEnvironment] {
        guard !values.isEmpty else { return self }
        var result = self
        for e in result.indices {
            for v in result[e].variables.indices where result[e].variables[v].value.isEmpty {
                if let value = values[result[e].variables[v].id] { result[e].variables[v].value = value }
            }
        }
        return result
    }
}
