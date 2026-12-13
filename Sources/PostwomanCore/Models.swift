import Foundation

// MARK: - HTTP Method

public enum HTTPMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
    case head = "HEAD"
    case options = "OPTIONS"

    public var id: String { rawValue }

    public var hasBodyByDefault: Bool {
        switch self {
        case .post, .put, .patch, .delete:
            return true
        case .get, .head, .options:
            return false
        }
    }
}

// MARK: - Key-Value Pair

public struct KeyValuePair: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var isEnabled: Bool
    public var note: String

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isEnabled: Bool = true,
        note: String = ""
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isEnabled = isEnabled
        self.note = note
    }

    /// Header-style pairs from a dictionary, sorted case-insensitively by key.
    public static func sorted(_ fields: [String: String]) -> [KeyValuePair] {
        fields
            .map { KeyValuePair(key: $0.key, value: $0.value) }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
    }
}

// MARK: - Multipart Field

public enum MultipartValueKind: String, Codable, CaseIterable, Sendable {
    case text = "Text"
    case file = "File"
}

public struct MultipartField: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var kind: MultipartValueKind
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        kind: MultipartValueKind = .text,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.kind = kind
        self.isEnabled = isEnabled
    }
}

// MARK: - Request Body

public enum RequestBodyType: String, Codable, CaseIterable, Sendable, Identifiable {
    case none = "None"
    case json = "JSON"
    case raw = "Raw"
    case urlEncoded = "Form URL-Encoded"
    case multipart = "Multipart Form"

    public var id: String { rawValue }

    public var defaultContentTypeHeader: String? {
        switch self {
        case .none: return nil
        case .json: return "application/json"
        case .raw: return "text/plain"
        case .urlEncoded: return "application/x-www-form-urlencoded"
        case .multipart: return nil // Generated with boundary at send time
        }
    }
}

public struct RequestBody: Codable, Equatable, Hashable, Sendable {
    public var type: RequestBodyType
    public var rawText: String
    public var formFields: [KeyValuePair]
    public var multipartFields: [MultipartField]

    public init(
        type: RequestBodyType = .none,
        rawText: String = "",
        formFields: [KeyValuePair] = [],
        multipartFields: [MultipartField] = []
    ) {
        self.type = type
        self.rawText = rawText
        self.formFields = formFields
        self.multipartFields = multipartFields
    }
}

// MARK: - Authentication

public enum AuthType: String, Codable, CaseIterable, Sendable, Identifiable {
    case none = "No Auth"
    case bearer = "Bearer Token"
    case basic = "Basic Auth"
    case apiKey = "API Key"

    public var id: String { rawValue }
}

public enum APIKeyLocation: String, Codable, CaseIterable, Sendable, Identifiable {
    case header = "Header"
    case queryParam = "Query Param"

    public var id: String { rawValue }
}

public struct AuthConfig: Codable, Equatable, Hashable, Sendable {
    public var type: AuthType
    public var bearerToken: String
    public var basicUsername: String
    public var basicPassword: String
    public var apiKeyName: String
    public var apiKeyValue: String
    public var apiKeyLocation: APIKeyLocation

    public init(
        type: AuthType = .none,
        bearerToken: String = "",
        basicUsername: String = "",
        basicPassword: String = "",
        apiKeyName: String = "X-API-Key",
        apiKeyValue: String = "",
        apiKeyLocation: APIKeyLocation = .header
    ) {
        self.type = type
        self.bearerToken = bearerToken
        self.basicUsername = basicUsername
        self.basicPassword = basicPassword
        self.apiKeyName = apiKeyName
        self.apiKeyValue = apiKeyValue
        self.apiKeyLocation = apiKeyLocation
    }
}

// MARK: - Scripts

/// JavaScript run around a request, like Postman's Pre-request and Post-response (Tests) scripts.
/// Collections and folders carry them too; they run outermost first.
public struct RequestScripts: Codable, Equatable, Hashable, Sendable {
    /// Runs before the request is built; can change the request and set variables.
    public var preRequest: String
    /// Runs after the response arrives; usually holds `pm.test` checks.
    public var postResponse: String

    public init(preRequest: String = "", postResponse: String = "") {
        self.preRequest = preRequest
        self.postResponse = postResponse
    }

    public var isEmpty: Bool {
        !Self.hasCode(preRequest) && !Self.hasCode(postResponse)
    }

    public func code(for phase: ScriptPhase) -> String {
        phase == .preRequest ? preRequest : postResponse
    }

    public mutating func setCode(_ code: String, for phase: ScriptPhase) {
        if phase == .preRequest { preRequest = code } else { postResponse = code }
    }

    /// False for an empty or whitespace-only script, which is skipped instead of run.
    public static func hasCode(_ code: String) -> Bool {
        !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preRequest = try c.decodeIfPresent(String.self, forKey: .preRequest) ?? ""
        postResponse = try c.decodeIfPresent(String.self, forKey: .postResponse) ?? ""
    }
}

// MARK: - Request Kind

/// What a request opens: an ordinary HTTP exchange or a WebSocket connection.
public enum RequestKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case http = "HTTP"
    case webSocket = "WebSocket"

    public var id: String { rawValue }
}

public enum WebSocketMessageFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case text = "Text"
    case json = "JSON"

    public var id: String { rawValue }
}

/// The message being composed in a WebSocket request, saved with it like Postman does.
public struct WebSocketDraft: Codable, Equatable, Hashable, Sendable {
    public var message: String
    public var format: WebSocketMessageFormat

    public init(message: String = "", format: WebSocketMessageFormat = .text) {
        self.message = message
        self.format = format
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        format = try c.decodeIfPresent(WebSocketMessageFormat.self, forKey: .format) ?? .text
    }
}

// MARK: - API Request

public struct APIRequest: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: RequestKind
    public var method: HTTPMethod
    public var url: String
    public var queryParams: [KeyValuePair]
    public var headers: [KeyValuePair]
    public var body: RequestBody
    public var auth: AuthConfig
    public var timeoutSeconds: Double
    public var followRedirects: Bool
    public var scripts: RequestScripts
    /// Only used when `kind` is `.webSocket`.
    public var webSocket: WebSocketDraft
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String = "Untitled Request",
        kind: RequestKind = .http,
        method: HTTPMethod = .get,
        url: String = "",
        queryParams: [KeyValuePair] = [],
        headers: [KeyValuePair] = [
            KeyValuePair(key: "Accept", value: "application/json", isEnabled: true)
        ],
        body: RequestBody = RequestBody(),
        auth: AuthConfig = AuthConfig(),
        timeoutSeconds: Double = 30,
        followRedirects: Bool = true,
        scripts: RequestScripts = RequestScripts(),
        webSocket: WebSocketDraft = WebSocketDraft(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.method = method
        self.url = url
        self.queryParams = queryParams
        self.headers = headers
        self.body = body
        self.auth = auth
        self.timeoutSeconds = timeoutSeconds
        self.followRedirects = followRedirects
        self.scripts = scripts
        self.webSocket = webSocket
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, method, url, queryParams, headers, body, auth, timeoutSeconds, followRedirects
        case scripts, webSocket, updatedAt
    }

    /// Requests saved before scripts or WebSockets existed have no `scripts`, `kind` or `webSocket` key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(RequestKind.self, forKey: .kind) ?? .http
        method = try c.decode(HTTPMethod.self, forKey: .method)
        url = try c.decode(String.self, forKey: .url)
        queryParams = try c.decode([KeyValuePair].self, forKey: .queryParams)
        headers = try c.decode([KeyValuePair].self, forKey: .headers)
        body = try c.decode(RequestBody.self, forKey: .body)
        auth = try c.decode(AuthConfig.self, forKey: .auth)
        timeoutSeconds = try c.decode(Double.self, forKey: .timeoutSeconds)
        followRedirects = try c.decode(Bool.self, forKey: .followRedirects)
        scripts = try c.decodeIfPresent(RequestScripts.self, forKey: .scripts) ?? RequestScripts()
        webSocket = try c.decodeIfPresent(WebSocketDraft.self, forKey: .webSocket) ?? WebSocketDraft()
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        // The query lives in the Params table. Older versions kept a query typed into the URL bar
        // in the URL itself, where the table couldn't show it.
        if url.contains("?") {
            let split = URLBuilder.splitBaseURLAndQueryParams(from: url, decodes: false)
            url = split.baseURL
            queryParams = split.params.filter { !$0.key.isEmpty } + queryParams
        }
    }

    public var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "Untitled Request" {
            return trimmed
        }
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedURL.isEmpty {
            return trimmedURL
        }
        return "Untitled Request"
    }
}

// MARK: - Collections & Folders

public struct RequestFolder: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var requests: [APIRequest]
    public var folders: [RequestFolder]
    public var scripts: RequestScripts

    public init(
        id: UUID = UUID(),
        name: String,
        requests: [APIRequest] = [],
        folders: [RequestFolder] = [],
        scripts: RequestScripts = RequestScripts()
    ) {
        self.id = id
        self.name = name
        self.requests = requests
        self.folders = folders
        self.scripts = scripts
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, requests, folders, scripts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        requests = try c.decode([APIRequest].self, forKey: .requests)
        folders = try c.decode([RequestFolder].self, forKey: .folders)
        scripts = try c.decodeIfPresent(RequestScripts.self, forKey: .scripts) ?? RequestScripts()
    }
}

public struct RequestCollection: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var requests: [APIRequest]
    public var folders: [RequestFolder]
    public var scripts: RequestScripts
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        requests: [APIRequest] = [],
        folders: [RequestFolder] = [],
        scripts: RequestScripts = RequestScripts(),
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.requests = requests
        self.folders = folders
        self.scripts = scripts
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, requests, folders, scripts, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        requests = try c.decode([APIRequest].self, forKey: .requests)
        folders = try c.decode([RequestFolder].self, forKey: .folders)
        scripts = try c.decodeIfPresent(RequestScripts.self, forKey: .scripts) ?? RequestScripts()
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }
}

extension RequestCollection {
    /// Names of the folders that lead to the request, outermost first: empty when it sits at the
    /// collection's root, `nil` when the collection doesn't hold it.
    public func folderPath(toRequest id: UUID) -> [String]? {
        if requests.contains(where: { $0.id == id }) { return [] }
        return Self.folderPath(to: id, in: folders)
    }

    /// The folders that lead to the request, outermost first: empty when it sits at the
    /// collection's root, `nil` when the collection doesn't hold it.
    public func folderChain(toRequest id: UUID) -> [RequestFolder]? {
        if requests.contains(where: { $0.id == id }) { return [] }
        return Self.folderChain(to: id, in: folders)
    }

    private static func folderChain(to id: UUID, in folders: [RequestFolder]) -> [RequestFolder]? {
        for folder in folders {
            if folder.requests.contains(where: { $0.id == id }) { return [folder] }
            if let rest = folderChain(to: id, in: folder.folders) { return [folder] + rest }
        }
        return nil
    }

    private static func folderPath(to id: UUID, in folders: [RequestFolder]) -> [String]? {
        for folder in folders {
            if folder.requests.contains(where: { $0.id == id }) { return [folder.name] }
            if let rest = folderPath(to: id, in: folder.folders) { return [folder.name] + rest }
        }
        return nil
    }
}

// MARK: - Environments

public struct EnvironmentVariable: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var isSecret: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        key: String = "",
        value: String = "",
        isSecret: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.key = key
        self.value = value
        self.isSecret = isSecret
        self.isEnabled = isEnabled
    }
}

public struct APIEnvironment: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var variables: [EnvironmentVariable]

    public init(
        id: UUID = UUID(),
        name: String,
        variables: [EnvironmentVariable] = []
    ) {
        self.id = id
        self.name = name
        self.variables = variables
    }

    public func dictionary() -> [String: String] {
        var result: [String: String] = [:]
        for item in variables where item.isEnabled {
            let trimmedKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                result[trimmedKey] = item.value
            }
        }
        return result
    }
}

// MARK: - History

public struct HistoryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var request: APIRequest
    public var statusCode: Int?
    public var durationMs: Double?
    public var sizeBytes: Int?
    public var errorMessage: String?
    public var timestamp: Date

    public init(
        id: UUID = UUID(),
        request: APIRequest,
        statusCode: Int? = nil,
        durationMs: Double? = nil,
        sizeBytes: Int? = nil,
        errorMessage: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.request = request
        self.statusCode = statusCode
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.errorMessage = errorMessage
        self.timestamp = timestamp
    }
}

// MARK: - HTTP Response

public enum ResponseContentType: String, Sendable {
    case json
    case html
    case xml
    case image
    case text
    case binary

    public var isMarkup: Bool { self == .html || self == .xml }
}

/// The request as it was built for the wire: variables resolved, auth and default headers applied.
public struct SentRequest: Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [KeyValuePair]
    public var body: Data?

    public init(method: String, url: String, headers: [KeyValuePair] = [], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    public init(_ urlRequest: URLRequest) {
        self.init(
            method: urlRequest.httpMethod ?? "GET",
            url: urlRequest.url?.absoluteString ?? "",
            headers: KeyValuePair.sorted(urlRequest.allHTTPHeaderFields ?? [:]),
            body: urlRequest.httpBody
        )
    }
}

/// One network hop of a request (a redirect chain has several), from `URLSessionTaskMetrics`.
public struct NetworkTransaction: Equatable, Sendable {
    public var method: String
    public var url: String
    public var statusCode: Int?
    /// Headers CFNetwork actually sent, including the ones it adds (Host, User-Agent, Accept-Encoding…).
    public var requestHeaders: [KeyValuePair]
    public var remoteAddress: String?
    public var remotePort: Int?
    public var localAddress: String?
    public var networkProtocol: String?
    public var tlsVersion: String?
    public var isReusedConnection: Bool
    public var timings: Timings

    public struct Timings: Equatable, Sendable {
        public var dnsMs: Double?
        public var connectMs: Double?
        public var tlsMs: Double?
        /// Time from the request being sent to the first response byte.
        public var waitingMs: Double?
        public var downloadMs: Double?
        public var totalMs: Double?

        public init(
            dnsMs: Double? = nil,
            connectMs: Double? = nil,
            tlsMs: Double? = nil,
            waitingMs: Double? = nil,
            downloadMs: Double? = nil,
            totalMs: Double? = nil
        ) {
            self.dnsMs = dnsMs
            self.connectMs = connectMs
            self.tlsMs = tlsMs
            self.waitingMs = waitingMs
            self.downloadMs = downloadMs
            self.totalMs = totalMs
        }
    }

    public init(
        method: String,
        url: String,
        statusCode: Int? = nil,
        requestHeaders: [KeyValuePair] = [],
        remoteAddress: String? = nil,
        remotePort: Int? = nil,
        localAddress: String? = nil,
        networkProtocol: String? = nil,
        tlsVersion: String? = nil,
        isReusedConnection: Bool = false,
        timings: Timings = Timings()
    ) {
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.requestHeaders = requestHeaders
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.localAddress = localAddress
        self.networkProtocol = networkProtocol
        self.tlsVersion = tlsVersion
        self.isReusedConnection = isReusedConnection
        self.timings = timings
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var statusText: String
    public var headers: [KeyValuePair]
    public var bodyData: Data
    public var durationMs: Double
    public var finalURL: String?
    public var errorMessage: String?
    public var receivedAt: Date
    /// What was sent; nil when the request could not be built (e.g. an invalid URL).
    public var sentRequest: SentRequest?
    /// Network hops in order; empty when the request never reached the network.
    public var transactions: [NetworkTransaction]

    public init(
        statusCode: Int = 0,
        statusText: String = "",
        headers: [KeyValuePair] = [],
        bodyData: Data = Data(),
        durationMs: Double = 0,
        finalURL: String? = nil,
        errorMessage: String? = nil,
        receivedAt: Date = Date(),
        sentRequest: SentRequest? = nil,
        transactions: [NetworkTransaction] = []
    ) {
        self.statusCode = statusCode
        self.statusText = statusText
        self.headers = headers
        self.bodyData = bodyData
        self.durationMs = durationMs
        self.finalURL = finalURL
        self.errorMessage = errorMessage
        self.receivedAt = receivedAt
        self.sentRequest = sentRequest
        self.transactions = transactions
    }

    public var isError: Bool {
        errorMessage != nil
    }

    public var sizeBytes: Int {
        bodyData.count
    }

    public var contentTypeHeader: String? {
        headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value
    }

    public var detectedContentType: ResponseContentType {
        let ct = (contentTypeHeader ?? "").lowercased()
        if ct.contains("json") || ct.contains("+json") {
            return .json
        }
        if ct.contains("html") {
            return .html
        }
        if ct.contains("xml") {
            return .xml
        }
        if ct.contains("image/") {
            return .image
        }
        if let raw = rawString {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
                (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
                if (try? JSONSerialization.jsonObject(with: bodyData)) != nil {
                    return .json
                }
            }
            // Markup sent as text/plain or with no Content-Type at all.
            if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") {
                let head = trimmed.prefix(512).lowercased()
                if head.hasPrefix("<!doctype html") || head.contains("<html") { return .html }
                if head.hasPrefix("<?xml") { return .xml }
            }
            return .text
        }
        return .binary
    }

    public var rawString: String? {
        String(data: bodyData, encoding: .utf8) ?? String(data: bodyData, encoding: .isoLatin1)
    }

    public var formattedDuration: String {
        if durationMs < 1000 {
            return String(format: "%.0f ms", durationMs)
        }
        return String(format: "%.2f s", durationMs / 1000.0)
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
    }
}

// MARK: - Tabs & Workspace State

public struct RequestTabState: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var request: APIRequest
    public var savedRequestID: UUID?
    /// The request as it was last saved (or opened clean). `nil` means the tab's contents were
    /// never saved anywhere (imported cURL, reopened history entry), so the tab is always dirty.
    public var baseline: APIRequest?

    /// True when the request differs from its last saved state; undoing every edit clears it.
    public var isDirty: Bool {
        guard let baseline else { return true }
        return !request.hasSameContent(as: baseline)
    }

    public init(
        id: UUID = UUID(),
        request: APIRequest = APIRequest(),
        savedRequestID: UUID? = nil,
        isDirty: Bool = false
    ) {
        self.id = id
        self.request = request
        self.savedRequestID = savedRequestID
        self.baseline = isDirty ? nil : request
    }

    /// Makes the current request the new saved state.
    public mutating func markSaved() {
        baseline = request
    }

    /// Forgets the saved state, e.g. when the saved request it came from is deleted.
    public mutating func markUnsaved() {
        baseline = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, request, savedRequestID, baseline
        case legacyIsDirty = "isDirty"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        request = try c.decode(APIRequest.self, forKey: .request)
        savedRequestID = try c.decodeIfPresent(UUID.self, forKey: .savedRequestID)
        if c.contains(.baseline) {
            baseline = try c.decodeIfPresent(APIRequest.self, forKey: .baseline)
        } else {
            // Workspaces saved before baselines existed only stored a flag.
            let wasDirty = try c.decodeIfPresent(Bool.self, forKey: .legacyIsDirty) ?? false
            baseline = wasDirty ? nil : request
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(request, forKey: .request)
        try c.encodeIfPresent(savedRequestID, forKey: .savedRequestID)
        try c.encodeIfPresent(baseline, forKey: .baseline)
    }
}

extension APIRequest {
    /// Compares what the user can edit, ignoring bookkeeping that changes on every keystroke or
    /// row re-creation: the request's own id, `updatedAt` and row ids.
    public func hasSameContent(as other: APIRequest) -> Bool {
        normalizedForComparison == other.normalizedForComparison
    }

    private var normalizedForComparison: APIRequest {
        let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        func strip(_ rows: [KeyValuePair]) -> [KeyValuePair] {
            rows.map { var row = $0; row.id = zero; return row }
        }
        var copy = self
        copy.id = zero
        copy.updatedAt = .distantPast
        copy.queryParams = strip(queryParams)
        copy.headers = strip(headers)
        copy.body.formFields = strip(body.formFields)
        copy.body.multipartFields = body.multipartFields.map { var field = $0; field.id = zero; return field }
        return copy
    }
}
