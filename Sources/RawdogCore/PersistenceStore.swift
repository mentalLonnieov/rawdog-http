import Foundation
import OSLog

public struct PersistedWorkspace: Codable, Equatable, Sendable {
    public var tabs: [RequestTabState]
    public var activeTabID: UUID?
    public var activeEnvironmentID: UUID?
    public var isVerticalSplit: Bool

    public init(
        tabs: [RequestTabState] = [RequestTabState()],
        activeTabID: UUID? = nil,
        activeEnvironmentID: UUID? = nil,
        isVerticalSplit: Bool = false
    ) {
        self.tabs = tabs
        self.activeTabID = activeTabID ?? tabs.first?.id
        self.activeEnvironmentID = activeEnvironmentID
        self.isVerticalSplit = isVerticalSplit
    }
}

public struct AppSnapshot: Codable, Equatable, Sendable {
    public var collections: [RequestCollection]
    public var environments: [APIEnvironment]
    public var history: [HistoryEntry]
    public var workspace: PersistedWorkspace

    public init(
        collections: [RequestCollection],
        environments: [APIEnvironment],
        history: [HistoryEntry],
        workspace: PersistedWorkspace
    ) {
        self.collections = collections
        self.environments = environments
        self.history = history
        self.workspace = workspace
    }
}

public final class PersistenceStore: Sendable {
    public let baseDirectory: URL
    /// Serial queue: JSON encoding + disk writes happen off the main thread, in submission order
    /// (an older snapshot can never overwrite a newer one).
    private let ioQueue = DispatchQueue(label: "rawdog.persistence", qos: .utility)
    private static let logger = Logger(subsystem: "local.personal.rawdog-http", category: "persistence")
    /// Encrypts the values of secret environment variables in `environments.json`; `nil` keeps them
    /// in plaintext.
    private let secrets: EnvironmentSecretVault?

    /// - Parameters:
    ///   - baseDirectory: where the JSON files go; `nil` for the app's folder in Application Support.
    ///   - secretStore: where the key that encrypts secret values goes. With no `baseDirectory` it
    ///     defaults to the Keychain; with one, secrets stay unencrypted unless a store is passed (so
    ///     tests stay off the Keychain).
    ///   - legacySecretStore: where an earlier version kept the secret values themselves; they are
    ///     moved into the file. Defaults to that Keychain item when `secretStore` defaults.
    public init(
        baseDirectory: URL? = nil,
        secretStore: (any SecretStore)? = nil,
        legacySecretStore: (any SecretStore)? = nil
    ) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            self.secrets = secretStore.map { EnvironmentSecretVault(keyStore: $0, legacyStore: legacySecretStore) }
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let directory = appSupport.appendingPathComponent(Self.directoryName, isDirectory: true)
            let legacy = appSupport.appendingPathComponent(Self.legacyDirectoryName, isDirectory: true)
            Self.adoptLegacyData(from: legacy, into: directory)
            // The old folder stays as a backup; it holds the same data, so it gets the same protection.
            Self.restrictPermissions(of: legacy)
            self.baseDirectory = directory
            self.secrets = EnvironmentSecretVault(
                keyStore: secretStore ?? KeychainSecretStore(),
                legacyStore: legacySecretStore ?? (secretStore == nil
                    ? KeychainSecretStore(account: KeychainSecretStore.legacyValuesAccount)
                    : nil)
            )
        }
    }

    static let directoryPermissions = 0o700
    static let filePermissions = 0o600

    /// Makes the folder and the files directly in it readable by their owner only.
    public static func restrictPermissions(of directory: URL, fileManager: FileManager = .default) {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        try? fileManager.setAttributes([.posixPermissions: directoryPermissions], ofItemAtPath: directory.path)
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        for file in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            try? fileManager.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: file.path)
        }
    }

    public static let directoryName = "Rawdog HTTP"
    /// Where the app kept its data while it was called Postwoman.
    public static let legacyDirectoryName = "Postwoman"

    /// Copies the data of the app's old name into its new folder the first time it runs under the
    /// new name. The old folder is left in place, as a backup.
    /// - Returns: true when data was copied.
    @discardableResult
    public static func adoptLegacyData(from legacy: URL, into directory: URL, fileManager: FileManager = .default) -> Bool {
        guard !fileManager.fileExists(atPath: directory.path),
              fileManager.fileExists(atPath: legacy.path) else { return false }
        do {
            try fileManager.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: legacy, to: directory)
            return true
        } catch {
            return false
        }
    }

    private var collectionsURL: URL { baseDirectory.appendingPathComponent("collections.json") }
    private var environmentsURL: URL { baseDirectory.appendingPathComponent("environments.json") }
    private var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }
    private var workspaceURL: URL { baseDirectory.appendingPathComponent("workspace.json") }

    public func loadAll() -> AppSnapshot {
        ioQueue.sync { loadSnapshot() }
    }

    private func loadSnapshot() -> AppSnapshot {
        do {
            try ensureDirectoryExists()
        } catch {
            Self.logger.error("Couldn't prepare the data directory: \(error.localizedDescription)")
        }
        Self.restrictPermissions(of: baseDirectory)

        let hasExistingCollections = FileManager.default.fileExists(atPath: collectionsURL.path)
        let collections: [RequestCollection] = decode(from: collectionsURL) ?? (hasExistingCollections ? [] : Self.starterCollections())
        let hasExistingEnvs = FileManager.default.fileExists(atPath: environmentsURL.path)
        let decodedEnvironments: [APIEnvironment]? = decode(from: environmentsURL)
        var environments = decodedEnvironments ?? (hasExistingEnvs ? [] : Self.starterEnvironments())
        if let secrets {
            let loaded = secrets.load(environments)
            environments = loaded.environments
            // Plaintext secrets, or ones an earlier version kept in the Keychain, are sealed now.
            if loaded.needsRewrite, decodedEnvironments != nil || !hasExistingEnvs { writeEnvironments(environments) }
        }
        let history: [HistoryEntry] = decode(from: historyURL) ?? []
        var workspace: PersistedWorkspace = decode(from: workspaceURL) ?? PersistedWorkspace()

        if workspace.tabs.isEmpty {
            let defaultReq = collections.first?.requests.first ?? APIRequest()
            let tab = RequestTabState(request: defaultReq, savedRequestID: defaultReq.id, isDirty: false)
            workspace.tabs = [tab]
            workspace.activeTabID = tab.id
        } else if workspace.activeTabID == nil || !workspace.tabs.contains(where: { $0.id == workspace.activeTabID }) {
            workspace.activeTabID = workspace.tabs.first?.id
        }

        if workspace.activeEnvironmentID == nil && !hasExistingEnvs {
            workspace.activeEnvironmentID = environments.first?.id
        }

        return AppSnapshot(
            collections: collections,
            environments: environments,
            history: history,
            workspace: workspace
        )
    }

    public func saveCollections(_ collections: [RequestCollection]) {
        enqueueWrite(collections, to: collectionsURL)
    }

    public func saveEnvironments(_ environments: [APIEnvironment]) {
        ioQueue.async { [self] in writeEnvironments(environments) }
    }

    private func writeEnvironments(_ environments: [APIEnvironment]) {
        do {
            try persistEnvironments(environments)
        } catch {
            Self.logger.error("Couldn't write environments.json: \(error.localizedDescription)")
        }
    }

    private func persistEnvironments(_ environments: [APIEnvironment]) throws {
        let prepared = try secrets?.prepareForDisk(environments) ?? environments
        try write(prepared, to: environmentsURL)
        secrets?.didWriteToDisk(environments)
    }

    /// Whether every secret value could be decrypted at launch (or since the key last changed).
    public var secretKeyStatus: SecretKeyStatus {
        ioQueue.sync { secrets?.status ?? .ready }
    }

    /// The key status and a short hash of the key (`nil` while there's no key), once the writes queued
    /// so far are done, so a key made by the last save counts.
    public func secretKeyState() async -> (status: SecretKeyStatus, fingerprint: String?) {
        await withCheckedContinuation { continuation in
            ioQueue.async { [secrets] in
                continuation.resume(returning: (secrets?.status ?? .ready, secrets?.keyFingerprint))
            }
        }
    }

    /// The short hash `secretKeyState()` reports for a key exported as text; `nil` if it isn't a key.
    public static func secretKeyFingerprint(ofExportedKey text: String) -> String? {
        EnvironmentSecretVault.parseKey(text).map(EnvironmentSecretVault.fingerprint(of:))
    }

    /// The key that encrypts secret values, as text to keep somewhere safe or take to another Mac.
    public func exportSecretKey() throws -> String {
        try ioQueue.sync {
            guard let secrets else { throw SecretKeyError.unavailable("secrets aren't encrypted") }
            return try secrets.exportKey()
        }
    }

    /// Replaces the key and saves the environments together. If no in-memory snapshot is supplied,
    /// uses the environments already on disk.
    /// - Returns: the secret values it unlocked, by variable id, for updating the caller's UI.
    public func importSecretKey(_ text: String, environments: [APIEnvironment]? = nil) throws -> [UUID: String] {
        try ioQueue.sync {
            guard let secrets else { throw SecretKeyError.unavailable("secrets aren't encrypted") }
            let current = try environments ?? loadEnvironmentsForKeyChange(secrets)
            if secrets.hasPendingKeyChange { try persistEnvironments(current) }
            return try secrets.importKey(text, environments: current) { try write($0, to: environmentsURL) }
        }
    }

    /// Starts over with a new key and drops secret values that are still locked.
    public func resetSecretKey(environments: [APIEnvironment]? = nil) throws {
        try ioQueue.sync {
            guard let secrets else { throw SecretKeyError.unavailable("secrets aren't encrypted") }
            let current = try environments ?? loadEnvironmentsForKeyChange(secrets)
            if secrets.hasPendingKeyChange { try persistEnvironments(current) }
            try secrets.resetKey(environments: current) { try write($0, to: environmentsURL) }
        }
    }

    private func loadEnvironmentsForKeyChange(_ secrets: EnvironmentSecretVault) throws -> [APIEnvironment] {
        let stored: [APIEnvironment]
        do {
            stored = try read(from: environmentsURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return secrets.load(stored).environments
    }

    public func saveHistory(_ history: [HistoryEntry]) {
        enqueueWrite(Array(history.prefix(200)), to: historyURL)
    }

    public func saveWorkspace(_ workspace: PersistedWorkspace) {
        enqueueWrite(workspace, to: workspaceURL)
    }

    /// Blocks until every queued write has hit the disk (call before reading or on app termination).
    public func flush() {
        ioQueue.sync {}
    }

    private func enqueueWrite<T: Encodable & Sendable>(_ value: T, to url: URL) {
        ioQueue.async { [self] in
            encode(value, to: url)
        }
    }

    private func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: Self.directoryPermissions]
        )
    }

    private func read<T: Decodable>(from url: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: Data(contentsOf: url))
    }

    private func decode<T: Decodable>(from url: URL) -> T? {
        do {
            return try read(from: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            Self.logger.error("Couldn't read \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
            return nil
        }
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try ensureDirectoryExists()
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
        do {
            try FileManager.default.setAttributes([.posixPermissions: Self.filePermissions], ofItemAtPath: url.path)
        } catch {
            // The atomic replacement has committed. A permission error cannot roll it back.
            Self.logger.error("Couldn't set permissions on \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
        }
    }

    @discardableResult
    private func encode<T: Encodable>(_ value: T, to url: URL) -> Bool {
        do {
            try write(value, to: url)
            return true
        } catch {
            Self.logger.error("Couldn't write \(url.lastPathComponent, privacy: .public): \(error.localizedDescription)")
            return false
        }
    }

    public static func starterCollections() -> [RequestCollection] {
        let getUsers = APIRequest(
            name: "Get Users",
            method: .get,
            url: "{{base_url}}/users",
            queryParams: [
                KeyValuePair(key: "_limit", value: "5", isEnabled: true)
            ],
            headers: [
                KeyValuePair(key: "Accept", value: "application/json", isEnabled: true)
            ]
        )

        let createPost = APIRequest(
            name: "Create Post",
            method: .post,
            url: "{{base_url}}/posts",
            headers: [
                KeyValuePair(key: "Accept", value: "application/json", isEnabled: true),
                KeyValuePair(key: "Content-Type", value: "application/json", isEnabled: true)
            ],
            body: RequestBody(
                type: .json,
                rawText: """
                {
                  "title": "Hello from Rawdog HTTP",
                  "body": "Fast, native macOS API client",
                  "userId": 1
                }
                """
            )
        )

        return [
            RequestCollection(
                name: "Demo API",
                requests: [getUsers, createPost],
                folders: []
            )
        ]
    }

    public static func starterEnvironments() -> [APIEnvironment] {
        [
            APIEnvironment(
                name: "Demo (JSONPlaceholder)",
                variables: [
                    EnvironmentVariable(key: "base_url", value: "https://jsonplaceholder.typicode.com", isEnabled: true),
                    EnvironmentVariable(key: "api_token", value: "demo-token-123", isSecret: true, isEnabled: true)
                ]
            ),
            APIEnvironment(
                name: "Localhost",
                variables: [
                    EnvironmentVariable(key: "base_url", value: "http://localhost:3000", isEnabled: true)
                ]
            )
        ]
    }
}
