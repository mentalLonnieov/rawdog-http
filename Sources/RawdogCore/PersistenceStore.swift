import Foundation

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
    /// Keeps the values of secret environment variables out of `environments.json`; `nil` keeps
    /// them in the file.
    private let secrets: EnvironmentSecretVault?

    /// - Parameters:
    ///   - baseDirectory: where the JSON files go; `nil` for the app's folder in Application Support.
    ///   - secretStore: where secret variable values go. With no `baseDirectory` it defaults to the
    ///     Keychain; with one, to the file (so tests stay off the Keychain unless they pass a store).
    public init(baseDirectory: URL? = nil, secretStore: (any SecretStore)? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
            self.secrets = secretStore.map(EnvironmentSecretVault.init)
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let directory = appSupport.appendingPathComponent(Self.directoryName, isDirectory: true)
            let legacy = appSupport.appendingPathComponent(Self.legacyDirectoryName, isDirectory: true)
            Self.adoptLegacyData(from: legacy, into: directory)
            // The old folder stays as a backup; it holds the same data, so it gets the same protection.
            Self.restrictPermissions(of: legacy)
            self.baseDirectory = directory
            self.secrets = EnvironmentSecretVault(store: secretStore ?? KeychainSecretStore())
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
        flush()
        ensureDirectoryExists()
        Self.restrictPermissions(of: baseDirectory)

        let hasExistingCollections = FileManager.default.fileExists(atPath: collectionsURL.path)
        let collections: [RequestCollection] = decode(from: collectionsURL) ?? (hasExistingCollections ? [] : Self.starterCollections())
        let hasExistingEnvs = FileManager.default.fileExists(atPath: environmentsURL.path)
        var environments: [APIEnvironment] = decode(from: environmentsURL) ?? (hasExistingEnvs ? [] : Self.starterEnvironments())
        if let secrets {
            let loaded = secrets.load(environments)
            environments = loaded.environments
            // Secret values a version without the Keychain left in the file are moved out of it now.
            if loaded.needsRewrite { saveEnvironments(environments) }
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
        ioQueue.async { [self] in
            encode(secrets?.prepareForDisk(environments) ?? environments, to: environmentsURL)
        }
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

    private func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: Self.directoryPermissions]
        )
    }

    private func decode<T: Decodable>(from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func encode<T: Encodable>(_ value: T, to url: URL) {
        ensureDirectoryExists()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return }
        // An atomic write makes a new file with the default (world-readable) mode.
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: Self.filePermissions], ofItemAtPath: url.path)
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
