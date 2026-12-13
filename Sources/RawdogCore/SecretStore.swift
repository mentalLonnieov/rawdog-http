import Foundation
import Security

/// Where the values of secret environment variables are kept instead of `environments.json`.
public protocol SecretStore: Sendable {
    /// The stored data, `nil` when nothing is stored. Throws when the store can't be read (the user
    /// denied access to the Keychain, for example), which is not the same as nothing stored.
    func load() throws -> Data?
    func save(_ data: Data) throws
}

public struct KeychainError: Error, LocalizedError, Equatable, Sendable {
    public let status: OSStatus

    public var errorDescription: String? {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return "Keychain: \(message)"
    }
}

/// One generic password item in the login Keychain. A single item for every secret means macOS asks
/// for access once (after each rebuild of an ad-hoc signed app), not once per variable.
public struct KeychainSecretStore: SecretStore {
    public static let defaultService = "local.personal.rawdog-http"
    public static let defaultAccount = "environment-secrets"

    public let service: String
    public let account: String

    public init(service: String = Self.defaultService, account: String = Self.defaultAccount) {
        self.service = service
        self.account = account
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
        item[kSecAttrLabel as String] = "Rawdog HTTP: secret environment variables"
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
    }

    /// Removes the item; used by tests.
    public func delete() {
        SecItemDelete(baseQuery as CFDictionary)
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
}

/// Moves the values of secret environment variables between `environments.json` and a
/// `SecretStore`. All values live in one store entry, keyed by the variable's id.
///
/// A secret's value in the file is empty once it is in the store. A value still in the file is newer
/// than the store's: it was written by a version that kept secrets there, or while the store could
/// not be written, so it is moved into the store on the next save.
final class EnvironmentSecretVault: @unchecked Sendable {
    private let store: any SecretStore
    private let lock = NSLock()
    /// What the store holds, as last read or written; `nil` until it was read.
    private var stored: [String: String]?
    /// The store couldn't be read at launch. It is then never written in this session, so the
    /// secrets it holds can't be overwritten with the empty values the app was left with.
    private var isUnreadable = false

    init(store: any SecretStore) {
        self.store = store
    }

    /// Fills in the secret values from the store.
    /// - Returns: the environments, and whether the file still holds secret values to move.
    func load(_ environments: [APIEnvironment]) -> (environments: [APIEnvironment], needsRewrite: Bool) {
        lock.withLock {
            let values: [String: String]
            do {
                let data = try store.load()
                values = try data.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
                stored = values
                isUnreadable = false
            } catch {
                isUnreadable = true
                return (environments, false)
            }

            var needsRewrite = false
            var result = environments
            for e in result.indices {
                for v in result[e].variables.indices where result[e].variables[v].isSecret {
                    let variable = result[e].variables[v]
                    if variable.value.isEmpty {
                        result[e].variables[v].value = values[variable.id.uuidString] ?? ""
                    } else {
                        needsRewrite = true
                    }
                }
            }
            return (result, needsRewrite)
        }
    }

    /// The environments as they are written to the file: secret values are saved to the store and
    /// left out. When the store can't be used they stay in the file rather than being lost.
    func prepareForDisk(_ environments: [APIEnvironment]) -> [APIEnvironment] {
        lock.withLock {
            guard !isUnreadable else { return environments }

            var values: [String: String] = [:]
            for environment in environments {
                for variable in environment.variables where variable.isSecret && !variable.value.isEmpty {
                    values[variable.id.uuidString] = variable.value
                }
            }

            if values != (stored ?? [:]) {
                do {
                    try store.save(try JSONEncoder().encode(values))
                    stored = values
                } catch {
                    return environments
                }
            }

            var result = environments
            for e in result.indices {
                for v in result[e].variables.indices where result[e].variables[v].isSecret {
                    result[e].variables[v].value = ""
                }
            }
            return result
        }
    }
}
