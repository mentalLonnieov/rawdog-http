import Foundation

// MARK: - Values

/// One WebSocket message: text or binary.
public enum WebSocketPayload: Equatable, Sendable {
    case text(String)
    case binary(Data)

    public var byteCount: Int {
        switch self {
        case .text(let text): return text.utf8.count
        case .binary(let data): return data.count
        }
    }

    /// The text, or binary data decoded as UTF-8 when it is valid UTF-8.
    public var displayText: String? {
        switch self {
        case .text(let text): return text
        case .binary(let data): return String(data: data, encoding: .utf8)
        }
    }
}

/// The server's answer to the opening handshake (101 on success).
public struct WebSocketHandshake: Equatable, Sendable {
    public var statusCode: Int
    public var headers: [KeyValuePair]

    public init(statusCode: Int, headers: [KeyValuePair] = []) {
        self.statusCode = statusCode
        self.headers = headers
    }

    init?(_ response: URLResponse?) {
        guard let http = response as? HTTPURLResponse else { return nil }
        statusCode = http.statusCode
        headers = http.allHeaderFields
            .compactMap { key, value in
                guard let k = key as? String else { return nil }
                return KeyValuePair(key: k, value: "\(value)")
            }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
    }

    public var statusText: String {
        statusCode == 101 ? "Switching Protocols"
            : HTTPURLResponse.localizedString(forStatusCode: statusCode).capitalized
    }
}

public enum WebSocketEvent: Equatable, Sendable {
    case opened(handshake: WebSocketHandshake?, subprotocol: String?)
    case received(WebSocketPayload)
    /// The connection closed; `code` is the close code (1000 for a normal close, 1006 when none came).
    case closed(code: Int, reason: String?)
    /// Connecting failed or the connection broke. The handshake is set when the server answered
    /// the upgrade with something other than 101.
    case failed(message: String, handshake: WebSocketHandshake?)
}

// MARK: - Handshake request

public enum WebSocketRequestBuilder {
    public enum BuildError: Error, LocalizedError, Equatable, Sendable {
        case unsupportedScheme(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedScheme(let scheme):
                return "WebSocket URLs start with ws:// or wss://, not \(scheme)://."
            }
        }
    }

    /// The opening handshake for a WebSocket request: URL with params and variables resolved,
    /// headers and auth applied. http(s) URLs and URLs without a scheme are turned into ws(s).
    public static func makeURLRequest(from request: APIRequest, variables: [String: String] = [:]) throws -> URLRequest {
        var handshake = request
        handshake.method = .get
        handshake.body = RequestBody()
        var urlRequest = try HTTPClient.makeURLRequest(from: handshake, variables: variables)
        guard let url = urlRequest.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return urlRequest
        }
        switch components.scheme?.lowercased() {
        case "ws", "wss": break
        case "http": components.scheme = "ws"
        case "https": components.scheme = "wss"
        case let other: throw BuildError.unsupportedScheme(other ?? "")
        }
        urlRequest.url = components.url
        // URLSession owns the upgrade headers; a copied Postman/browser header would break it.
        for header in ["Connection", "Upgrade", "Sec-WebSocket-Key", "Sec-WebSocket-Version", "Sec-WebSocket-Extensions"] {
            urlRequest.setValue(nil, forHTTPHeaderField: header)
        }
        return urlRequest
    }

    /// Text to send for a composed message: variables resolved, JSON comments removed.
    public static func messageText(_ draft: WebSocketDraft, variables: [String: String] = [:]) -> String {
        let source = draft.format == .json ? JSONFormatter.sanitizeJSONC(draft.message) : draft.message
        return VariableResolver.resolve(source, variables: variables)
    }
}

// MARK: - Connection

/// One WebSocket connection over `URLSessionWebSocketTask`. Everything that happens on it comes out
/// of `events`, in order, ending with `.closed` or `.failed`.
public final class WebSocketConnection: Sendable {
    public let events: AsyncStream<WebSocketEvent>
    public let urlRequest: URLRequest

    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let relay: Relay

    /// - Parameter connectTimeout: How long the handshake may take before connecting fails.
    public init(urlRequest: URLRequest, connectTimeout: TimeInterval = 30, maximumMessageSize: Int = 64 << 20) {
        var request = urlRequest
        // The request timeout would also end an idle connection; the handshake has its own below.
        request.timeoutInterval = 7 * 24 * 3600
        self.urlRequest = request

        let (stream, continuation) = AsyncStream<WebSocketEvent>.makeStream()
        events = stream
        relay = Relay(continuation: continuation, connectTimeout: connectTimeout)

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 7 * 24 * 3600
        config.timeoutIntervalForResource = 7 * 24 * 3600
        // The session keeps its delegate until it is invalidated, which `Relay.finish` does.
        session = URLSession(configuration: config, delegate: relay, delegateQueue: nil)
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = maximumMessageSize
        relay.attach(session: session, task: task)
    }

    public func connect() {
        relay.start()?.resume()
    }

    deinit {
        relay.dispose()
    }

    public func send(_ payload: WebSocketPayload) async throws {
        switch payload {
        case .text(let text): try await task.send(.string(text))
        case .binary(let data): try await task.send(.data(data))
        }
    }

    /// Sends a ping and waits for the pong.
    public func ping() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    /// Starts the closing handshake; `.closed` follows once the server answers (or right away
    /// when the connection never opened).
    public func close(code: Int = 1000, reason: String? = nil) {
        relay.close(code: code, reason: reason)
    }
}

/// Session delegate and receive loop. Delivers each event once, in order, and tears the session
/// down after the last one.
private final class Relay: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<WebSocketEvent>.Continuation
    private let connectTimeout: TimeInterval
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var isStarted = false
    private var isOpen = false
    private var isFinished = false
    private var timeoutTask: Task<Void, Never>?

    init(continuation: AsyncStream<WebSocketEvent>.Continuation, connectTimeout: TimeInterval) {
        self.continuation = continuation
        self.connectTimeout = connectTimeout
    }

    func attach(session: URLSession, task: URLSessionWebSocketTask) {
        lock.withLock {
            self.session = session
            self.task = task
        }
    }

    func start() -> URLSessionWebSocketTask? {
        lock.withLock {
            guard let task, !isStarted, !isFinished else { return nil }
            isStarted = true
            let timeout = connectTimeout
            timeoutTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(timeout))
                } catch {
                    return
                }
                self?.finish(.failed(message: "Timed out connecting after \(timeout.formatted()) s.", handshake: nil), onlyBeforeOpen: true)
            }
            return task
        }
    }

    func dispose() {
        finish(.closed(code: 1000, reason: nil))
    }

    func close(code: Int, reason: String?) {
        let (task, open) = lock.withLock { (self.task, isOpen) }
        guard let task else { return }
        if !open, finish(.closed(code: code, reason: "Cancelled before the connection opened."), onlyBeforeOpen: true) {
            return
        }
        // The handshake can complete between reading `isOpen` and calling `finish`.
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.map { Data($0.utf8) })
    }

    private func yield(_ event: WebSocketEvent) {
        lock.withLock {
            guard !isFinished else { return }
            continuation.yield(event)
        }
    }

    /// Delivers the last event, ends the stream and lets the session go.
    @discardableResult
    private func finish(_ event: WebSocketEvent, onlyBeforeOpen: Bool = false) -> Bool {
        let (session, timer): (URLSession?, Task<Void, Never>?) = lock.withLock {
            guard !isFinished, !onlyBeforeOpen || !isOpen else { return (nil, nil) }
            isFinished = true
            continuation.yield(event)
            continuation.finish()
            defer { self.session = nil; self.task = nil; timeoutTask = nil }
            return (self.session, timeoutTask)
        }
        timer?.cancel()
        session?.invalidateAndCancel()
        return session != nil
    }

    private func receiveNext(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                self.yield(.received(.text(text)))
                self.receiveNext(task)
            case .success(.data(let data)):
                self.yield(.received(.binary(data)))
                self.receiveNext(task)
            case .success:
                self.receiveNext(task)
            case .failure(let error):
                if task.closeCode != .invalid {
                    self.finish(.closed(code: task.closeCode.rawValue, reason: Self.reason(task.closeReason)))
                } else {
                    self.finish(.failed(message: Self.describe(error, response: task.response), handshake: WebSocketHandshake(task.response)))
                }
            }
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let event = WebSocketEvent.opened(handshake: WebSocketHandshake(webSocketTask.response), subprotocol: `protocol`)
        let opened = lock.withLock {
            guard !isFinished else { return false }
            isOpen = true
            timeoutTask?.cancel()
            timeoutTask = nil
            continuation.yield(event)
            return true
        }
        if opened { receiveNext(webSocketTask) }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(.closed(code: closeCode.rawValue, reason: Self.reason(reason)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        if webSocketTask.closeCode != .invalid {
            finish(.closed(code: webSocketTask.closeCode.rawValue, reason: Self.reason(webSocketTask.closeReason)))
        } else if let error {
            finish(.failed(message: Self.describe(error, response: task.response), handshake: WebSocketHandshake(task.response)))
        } else {
            finish(.closed(code: 1006, reason: nil))
        }
    }

    private static func reason(_ data: Data?) -> String? {
        guard let data, !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func describe(_ error: Error, response: URLResponse?) -> String {
        if let http = response as? HTTPURLResponse, http.statusCode != 101 {
            let text = HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized
            return "The server refused the WebSocket upgrade: \(http.statusCode) \(text)."
        }
        if (error as? URLError)?.code == .cancelled { return "Connection cancelled." }
        return error.localizedDescription
    }
}
