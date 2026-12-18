import CryptoKit
import Foundation
import Network
import Security
import Testing
@testable import RawdogCore

// MARK: - Redirects

@Suite("Credentials on redirect")
struct RedirectCredentialTests {
    @Test func picksTheHeadersThatCarryCredentials() throws {
        let request = APIRequest(
            url: "https://api.test/items",
            headers: [
                KeyValuePair(key: "Accept", value: "application/json"),
                KeyValuePair(key: "session-key", value: "literal"),
                KeyValuePair(key: "X-Tenant", value: "{{tenant_secret}}"),
                KeyValuePair(key: "X-Trace", value: "{{trace_id}}"),
                KeyValuePair(key: "X-Disabled-Token", value: "t", isEnabled: false),
            ],
            auth: AuthConfig(type: .apiKey, apiKeyName: "{{key_header}}", apiKeyValue: "v", apiKeyLocation: .header)
        )
        let (_, names) = try HTTPClient.prepareURLRequest(
            from: request,
            variables: ["key_header": "X-Partner"],
            trackingSecrets: ["tenant_secret"]
        )
        #expect(names == ["authorization", "proxy-authorization", "cookie", "x-partner", "session-key", "x-tenant"])
    }

    @Test func dropsCredentialsOnAnotherOriginAndRestoresThemOnTheOriginal() throws {
        var original = URLRequest(url: try #require(URL(string: "https://api.test/start")))
        original.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        original.setValue("a=1", forHTTPHeaderField: "Cookie")
        original.setValue("k", forHTTPHeaderField: "X-API-Key")
        original.setValue("json", forHTTPHeaderField: "Accept")
        let sensitive: Set<String> = ["authorization", "cookie", "x-api-key"]

        func hop(to url: String, carrying headers: [String: String]) throws -> URLRequest {
            var next = URLRequest(url: try #require(URL(string: url)))
            headers.forEach { next.setValue($0.value, forHTTPHeaderField: $0.key) }
            return RedirectPolicy.request(next, redirectedFrom: original, sensitiveHeaders: sensitive)
        }
        let copied = ["X-API-Key": "k", "Cookie": "a=1; chain=2", "Accept": "json"]

        let elsewhere = try hop(to: "https://evil.test/landing", carrying: copied)
        #expect(elsewhere.value(forHTTPHeaderField: "X-API-Key") == nil)
        #expect(elsewhere.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(elsewhere.value(forHTTPHeaderField: "Accept") == "json")

        let downgraded = try hop(to: "http://api.test/start", carrying: copied)
        #expect(downgraded.value(forHTTPHeaderField: "X-API-Key") == nil)

        let otherPort = try hop(to: "https://api.test:8443/start", carrying: copied)
        #expect(otherPort.value(forHTTPHeaderField: "X-API-Key") == nil)

        // Back on the original origin after a hop elsewhere: the user's values, not the copies.
        let back = try hop(to: "https://API.test:443/next", carrying: ["Accept": "json"])
        #expect(back.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(back.value(forHTTPHeaderField: "X-API-Key") == "k")
        #expect(back.value(forHTTPHeaderField: "Cookie") == "a=1")
    }

    @Test func httpClientKeepsCredentialsFromAnotherHost() async throws {
        let target = try RecordingHTTPServer { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok" }
        defer { target.stop() }
        let targetPort = try await target.start()
        let origin = try RecordingHTTPServer { _ in
            "HTTP/1.1 302 Found\r\nLocation: http://localhost:\(targetPort)/landing\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        defer { origin.stop() }
        let originPort = try await origin.start()

        let response = await HTTPClient().send(
            request: APIRequest(
                url: "http://127.0.0.1:\(originPort)/start",
                headers: [
                    KeyValuePair(key: "Accept", value: "application/json"),
                    KeyValuePair(key: "session-key", value: "SESSION"),
                    KeyValuePair(key: "Cookie", value: "sid=COOKIE"),
                    KeyValuePair(key: "X-Tenant-{{$guid}}", value: "{{$timestamp}}"),
                ],
                auth: AuthConfig(type: .apiKey, apiKeyName: "X-Partner-{{$randomUUID}}", apiKeyValue: "{{api_key}}")
            ),
            variables: ["api_key": "APIKEY", "$timestamp": "TENANT"],
            secretNames: ["$timestamp"]
        )

        #expect(response.statusCode == 200)
        let first = try #require(origin.requests.first)
        let keyHeader = try #require(first.headers.keys.first { $0.hasPrefix("x-partner-") })
        let tenantHeader = try #require(first.headers.keys.first { $0.hasPrefix("x-tenant-") })
        #expect(first.headers[keyHeader] == "APIKEY")
        #expect(first.headers[tenantHeader] == "TENANT")
        #expect(first.headers["session-key"] == "SESSION")
        let landed = try #require(target.requests.first)
        #expect(landed.path == "/landing")
        #expect(landed.headers["accept"] == "application/json")
        #expect(landed.headers[keyHeader] == nil)
        #expect(landed.headers["session-key"] == nil)
        #expect(landed.headers["cookie"] == nil)
        #expect(landed.headers[tenantHeader] == nil)
    }

    @Test func httpClientKeepsCredentialsOnTheSameHost() async throws {
        let server = try RecordingHTTPServer { path in
            path == "/start"
                ? "HTTP/1.1 302 Found\r\nLocation: /final\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
        }
        defer { server.stop() }
        let port = try await server.start()

        let response = await HTTPClient().send(
            request: APIRequest(
                url: "http://127.0.0.1:\(port)/start",
                headers: [KeyValuePair(key: "Cookie", value: "sid=COOKIE")],
                auth: AuthConfig(type: .apiKey, apiKeyName: "X-API-Key", apiKeyValue: "APIKEY")
            )
        )

        #expect(response.statusCode == 200)
        let final = try #require(server.requests.first { $0.path == "/final" })
        #expect(final.headers["x-api-key"] == "APIKEY")
        #expect(final.headers["cookie"] == "sid=COOKIE")
    }

    @Test func redirectCookiesRespectThePathBoundary() async throws {
        let server = try RecordingHTTPServer { path in
            switch path {
            case "/start":
                return "HTTP/1.1 302 Found\r\nLocation: /api/next\r\nSet-Cookie: sample=1; Path=/api\r\nContent-Length: 0\r\n\r\n"
            case "/api/next":
                return "HTTP/1.1 302 Found\r\nLocation: /api-other\r\nContent-Length: 0\r\n\r\n"
            default:
                return "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
            }
        }
        defer { server.stop() }
        let port = try await server.start()
        let response = await HTTPClient().send(request: APIRequest(url: "http://127.0.0.1:\(port)/start"))

        #expect(response.statusCode == 200)
        let matching = try #require(server.requests.first { $0.path == "/api/next" })
        let other = try #require(server.requests.first { $0.path == "/api-other" })
        #expect(matching.headers["cookie"] == "sample=1")
        #expect(other.headers["cookie"] == nil)
    }

    @Test func sendRequestFromAScriptKeepsCredentialsFromAnotherHost() async throws {
        let target = try RecordingHTTPServer { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok" }
        defer { target.stop() }
        let targetPort = try await target.start()
        let origin = try RecordingHTTPServer { _ in
            "HTTP/1.1 302 Found\r\nLocation: http://localhost:\(targetPort)/landing\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        defer { origin.stop() }
        let originPort = try await origin.start()

        let spec = #"{"url":"http://127.0.0.1:\#(originPort)/start","method":"GET","headers":[["X-Auth-Token","TOKEN"],["Accept","text/plain"]]}"#
        let output = await Task.detached { ScriptHTTP.perform(spec, cancellation: ScriptCancellation()) }.value

        #expect(output.contains(#""code":200"#))
        let landed = try #require(target.requests.first)
        #expect(landed.headers["accept"] == "text/plain")
        #expect(landed.headers["x-auth-token"] == nil)
    }
}

// MARK: - Secret variables

@Suite("Secret variables at rest")
struct SecretStorageTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("RawdogSecrets-\(UUID().uuidString)", isDirectory: true)
    }

    private func environment(secret: String = "s3cr3t") -> APIEnvironment {
        APIEnvironment(name: "Prod", variables: [
            EnvironmentVariable(key: "base_url", value: "https://api.test"),
            EnvironmentVariable(key: "token", value: secret, isSecret: true),
        ])
    }

    private func fileText(_ directory: URL) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("environments.json"), encoding: .utf8)
    }

    private func sealedValue(_ directory: URL) throws -> String {
        let data = try Data(contentsOf: directory.appendingPathComponent("environments.json"))
        let environments = try JSONDecoder().decode([APIEnvironment].self, from: data)
        return try #require(environments.first?.variables.last?.value)
    }

    @Test func encryptsSecretValuesInTheFile() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = InMemorySecretStore()

        let store = PersistenceStore(baseDirectory: directory, secretStore: key)
        store.saveEnvironments([environment()])
        store.flush()

        let text = try fileText(directory)
        #expect(!text.contains("s3cr3t"))
        #expect(text.contains("api.test"))
        #expect(try sealedValue(directory).hasPrefix("rawdog-sealed:v1:"))
        // Only the key is outside the file.
        #expect(try #require(key.storedData).count == 32)

        let reloaded = PersistenceStore(baseDirectory: directory, secretStore: key)
        #expect(reloaded.loadAll().environments.first?.variables.map(\.value) == ["https://api.test", "s3cr3t"])
        #expect(reloaded.secretKeyStatus == .ready)
    }

    @Test func leavesAnUnchangedValueAsItWas() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        var env = environment()
        store.saveEnvironments([env])
        store.flush()
        let first = try sealedValue(directory)

        env.variables[0].value = "https://other.test"
        store.saveEnvironments([env])
        store.flush()
        #expect(try sealedValue(directory) == first)

        env.variables[1].value = "n3w"
        store.saveEnvironments([env])
        store.flush()
        #expect(try sealedValue(directory) != first)
    }

    @Test func encryptsSecretsAnOlderVersionLeftInPlaintext() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = PersistenceStore(baseDirectory: directory)
        plain.saveEnvironments([environment()])
        plain.flush()
        #expect(try fileText(directory).contains("s3cr3t"))

        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        let loaded = store.loadAll()
        store.flush()

        #expect(loaded.environments.first?.variables.last?.value == "s3cr3t")
        #expect(!(try fileText(directory).contains("s3cr3t")))
    }

    @Test func movesValuesOutOfTheOldKeychainItem() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // What the previous version wrote: an empty value in the file, the value in the Keychain.
        var env = environment()
        let id = env.variables[1].id
        env.variables[1].value = ""
        let plain = PersistenceStore(baseDirectory: directory)
        plain.saveEnvironments([env])
        plain.flush()
        let legacy = InMemorySecretStore(data: try JSONEncoder().encode([id.uuidString: "s3cr3t"]))

        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore(), legacySecretStore: legacy)
        #expect(store.loadAll().environments.first?.variables.last?.value == "s3cr3t")
        store.flush()

        #expect(try sealedValue(directory).hasPrefix("rawdog-sealed:v1:"))
        #expect(legacy.storedData == nil)
    }

    @Test func keepsTheOldKeychainItemUntilItsValuesAreEncrypted() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var env = environment()
        let id = env.variables[1].id
        env.variables[1].value = ""
        let plain = PersistenceStore(baseDirectory: directory)
        plain.saveEnvironments([env])
        plain.flush()
        let legacyData = try JSONEncoder().encode([id.uuidString: "s3cr3t"])
        let legacy = InMemorySecretStore(data: legacyData)
        let key = InMemorySecretStore()
        key.failure = KeychainError(status: errSecAuthFailed)

        let store = PersistenceStore(baseDirectory: directory, secretStore: key, legacySecretStore: legacy)
        _ = store.loadAll()
        store.flush()

        #expect(legacy.storedData == legacyData)
    }

    @Test func keepsTheOldKeychainItemWhenItHoldsValuesOfUnknownVariables() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let plain = PersistenceStore(baseDirectory: directory)
        plain.saveEnvironments([environment()])
        plain.flush()
        let legacyData = try JSONEncoder().encode([UUID().uuidString: "orphan"])
        let legacy = InMemorySecretStore(data: legacyData)

        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore(), legacySecretStore: legacy)
        _ = store.loadAll()
        store.flush()

        #expect(try sealedValue(directory).hasPrefix("rawdog-sealed:v1:"))
        #expect(legacy.storedData == legacyData)
    }

    @Test func keepsLegacyValuesWhenTheFileHoldsADifferentValue() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let env = environment(secret: "current")
        let id = env.variables[1].id
        let legacyData = try JSONEncoder().encode([id.uuidString: "legacy"])
        let legacy = InMemorySecretStore(data: legacyData)
        let plain = PersistenceStore(baseDirectory: directory)
        plain.saveEnvironments([env])
        plain.flush()

        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore(), legacySecretStore: legacy)
        #expect(store.loadAll().environments.first?.variables.last?.value == "current")
        store.flush()
        #expect(legacy.storedData == legacyData)
    }

    @Test func keepsPlaintextWhenNoKeyCanBeSaved() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = InMemorySecretStore()
        key.failure = KeychainError(status: errSecAuthFailed)

        let store = PersistenceStore(baseDirectory: directory, secretStore: key)
        store.saveEnvironments([environment()])
        store.flush()

        #expect(try fileText(directory).contains("s3cr3t"))
    }

    @Test func keepsEncryptedValuesWhenTheKeychainCannotBeRead() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = InMemorySecretStore()
        let first = PersistenceStore(baseDirectory: directory, secretStore: key)
        first.saveEnvironments([environment()])
        first.flush()
        let sealed = try sealedValue(directory)
        let keptKey = key.storedData

        // Access denied at launch: the secret comes up empty, and later saves must not wipe it.
        key.failure = KeychainError(status: errSecAuthFailed)
        let second = PersistenceStore(baseDirectory: directory, secretStore: key)
        var environments = second.loadAll().environments
        #expect(environments.first?.variables.last?.value == "")
        #expect(second.secretKeyStatus == .keychainUnavailable(count: 1))
        key.failure = nil
        environments[0].variables[0].value = "https://other.test"
        second.saveEnvironments(environments)
        second.flush()

        #expect(try sealedValue(directory) == sealed)
        #expect(key.storedData == keptKey)
        #expect(PersistenceStore(baseDirectory: directory, secretStore: key).loadAll()
            .environments.first?.variables.map(\.value) == ["https://other.test", "s3cr3t"])
    }

    @Test func importingTheKeyUnlocksValuesOnAnotherMac() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        first.saveEnvironments([environment()])
        first.flush()
        let exported = try first.exportSecretKey()
        #expect(exported.hasPrefix("rawdog-key:v1:"))
        let sealed = try sealedValue(directory)

        // The data folder without the key: the value is locked and stays in the file.
        let importedKeyStore = InMemorySecretStore()
        let second = PersistenceStore(baseDirectory: directory, secretStore: importedKeyStore)
        var environments = second.loadAll().environments
        let id = try #require(environments.first?.variables.last?.id)
        #expect(environments.first?.variables.last?.value == "")
        #expect(second.secretKeyStatus == .locked(count: 1))
        second.saveEnvironments(environments)
        second.flush()
        #expect(try sealedValue(directory) == sealed)

        #expect(throws: SecretKeyError.malformed) { try second.importSecretKey("not a key") }
        let other = try PersistenceStore(baseDirectory: makeDirectory(), secretStore: InMemorySecretStore()).exportSecretKey()
        #expect(throws: SecretKeyError.doesNotMatch) { try second.importSecretKey(other) }

        let unlocked = try second.importSecretKey("  \(exported)\n")
        #expect(unlocked == [id: "s3cr3t"])
        #expect(second.secretKeyStatus == .ready)
        environments = environments.fillingSecretValues(unlocked)
        #expect(environments.first?.variables.last?.value == "s3cr3t")
        let reopened = PersistenceStore(baseDirectory: directory, secretStore: importedKeyStore)
        #expect(reopened.loadAll().environments.first?.variables.last?.value == "s3cr3t")
    }

    @Test func resettingTheKeyDropsLockedValues() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        first.saveEnvironments([environment()])
        first.flush()

        let second = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        let environments = second.loadAll().environments
        try second.resetSecretKey()
        #expect(second.secretKeyStatus == .ready)
        second.saveEnvironments(environments)
        second.flush()

        #expect(try sealedValue(directory) == "")
    }

    @Test func failedRotationKeepsTheOriginalKeyAndFileReadable() throws {
        let directory = makeDirectory()
        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: directory) }
        let key = InMemorySecretStore()
        let store = PersistenceStore(baseDirectory: directory, secretStore: key)
        let env = environment()
        store.saveEnvironments([env])
        store.flush()
        let originalKey = try #require(key.storedData)
        let file = directory.appendingPathComponent("environments.json")
        let backup = directory.appendingPathComponent("previous.json")
        try fileManager.moveItem(at: file, to: backup)
        try fileManager.createDirectory(at: file, withIntermediateDirectories: false)
        try Data([1]).write(to: file.appendingPathComponent("keeps-directory-nonempty"))

        #expect(throws: (any Error).self) { try store.resetSecretKey(environments: [env]) }
        #expect(key.storedData == originalKey)
        try fileManager.removeItem(at: file)
        try fileManager.moveItem(at: backup, to: file)
        let reopened = PersistenceStore(baseDirectory: directory, secretStore: key)
        #expect(reopened.loadAll().environments.first?.variables.last?.value == "s3cr3t")
    }

    @Test func reopensAfterAnInterruptedRotationBeforeReplacingTheFile() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = InMemorySecretStore()
        let store = PersistenceStore(baseDirectory: directory, secretStore: key)
        store.saveEnvironments([environment()])
        store.flush()
        let previous = try #require(key.storedData)
        let next = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let previousCiphertext = try sealedValue(directory)
        try key.save(next + previous)

        let reopened = PersistenceStore(baseDirectory: directory, secretStore: key)
        #expect(reopened.loadAll().environments.first?.variables.last?.value == "s3cr3t")
        #expect(reopened.secretKeyStatus == .ready)
        #expect(key.storedData == next)
        #expect(try sealedValue(directory) != previousCiphertext)
    }

    @Test func fingerprintTellsWhichKeyWasSaved() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PersistenceStore(baseDirectory: directory, secretStore: InMemorySecretStore())
        #expect(await store.secretKeyState().fingerprint == nil)

        // The first secret value makes the key; the state waits for that save.
        store.saveEnvironments([environment()])
        let fingerprint = try #require(await store.secretKeyState().fingerprint)
        #expect(PersistenceStore.secretKeyFingerprint(ofExportedKey: try store.exportSecretKey()) == fingerprint)
        #expect(PersistenceStore.secretKeyFingerprint(ofExportedKey: "not a key") == nil)

        try store.resetSecretKey()
        #expect(await store.secretKeyState().fingerprint != fingerprint)
        #expect(store.loadAll().environments.first?.variables.last?.value == "s3cr3t")
    }

    @Test func aSealedValueOnlyOpensInItsOwnVariable() throws {
        let key = SymmetricKey(size: .bits256)
        let sealed = try #require(EnvironmentSecretVault.seal("s3cr3t", id: UUID(), key: key))
        #expect(EnvironmentSecretVault.open(sealed, id: UUID(), key: key) == nil)
    }

    @Test func dataIsReadableByItsOwnerOnly() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let old = directory.appendingPathComponent("history.json")
        try Data("[]".utf8).write(to: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: old.path)

        let store = PersistenceStore(baseDirectory: directory)
        _ = store.loadAll()
        store.saveCollections([])
        store.flush()

        func mode(_ url: URL) throws -> Int {
            try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        #expect(try mode(directory) == 0o700)
        #expect(try mode(old) == 0o600)
        #expect(try mode(directory.appendingPathComponent("collections.json")) == 0o600)
    }

    @Test func keychainStoreRoundTrips() throws {
        let keychain = KeychainSecretStore(service: "local.personal.rawdog-http.tests", account: UUID().uuidString)
        defer { try? keychain.delete() }
        #expect(try keychain.load() == nil)
        try keychain.save(Data("one".utf8))
        try keychain.save(Data("two".utf8))
        #expect(try keychain.load() == Data("two".utf8))
    }
}

// MARK: - Test server

/// HTTP server on a random localhost port that records each request's path and headers and
/// answers with the response `respond` gives for the path.
private final class RecordingHTTPServer: @unchecked Sendable {
    struct Received: Sendable {
        var path: String
        /// Lowercased names.
        var headers: [String: String]
    }

    private let listener: NWListener
    private let respond: @Sendable (String) -> String
    private let queue = DispatchQueue(label: "RecordingHTTPServer")
    private let lock = NSLock()
    private var received: [Received] = []

    var requests: [Received] { lock.withLock { received } }

    init(respond: @escaping @Sendable (String) -> String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.respond = respond
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            read(connection, buffer: Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            let text = String(decoding: buffer, as: UTF8.self)
            guard let end = text.range(of: "\r\n\r\n") else {
                if isComplete || error != nil { connection.cancel() } else { read(connection, buffer: buffer) }
                return
            }
            let lines = text[..<end.lowerBound].components(separatedBy: "\r\n")
            let path = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            lock.withLock { received.append(Received(path: path, headers: headers)) }
            connection.send(content: Data(respond(path).utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    func stop() {
        listener.cancel()
    }
}
