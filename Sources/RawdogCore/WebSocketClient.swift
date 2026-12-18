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

/// The relay serializes access. A terminal event always fits after the accepted messages.
struct WebSocketEventBuffer {
    private static let countLimit = 32
    private static let byteLimit = 32 << 20
    private var pending: [(event: WebSocketEvent, bytes: Int)] = []
    private var pendingBytes = 0
    private var waiter: CheckedContinuation<WebSocketEvent?, Never>?
    private(set) var isFinished = false

    var acceptsMore: Bool { pending.count < Self.countLimit && pendingBytes < Self.byteLimit }

    mutating func append(_ event: WebSocketEvent, bytes: Int) {
        guard !isFinished else { return }
        deliver(event, bytes: bytes)
    }

    mutating func finish(with event: WebSocketEvent) {
        guard !isFinished else { return }
        isFinished = true
        deliver(event, bytes: 0)
    }

    mutating func next(_ continuation: CheckedContinuation<WebSocketEvent?, Never>) {
        if let event = pop() {
            continuation.resume(returning: event)
        } else if isFinished || waiter != nil {
            continuation.resume(returning: nil)
        } else {
            waiter = continuation
        }
    }

    mutating func pop() -> WebSocketEvent? {
        guard !pending.isEmpty else { return nil }
        let next = pending.removeFirst()
        pendingBytes -= next.bytes
        return next.event
    }

    private mutating func deliver(_ event: WebSocketEvent, bytes: Int) {
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: event)
        } else {
            pending.append((event, bytes))
            pendingBytes += bytes
        }
    }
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

    private let task: URLSessionWebSocketTask
    private let relay: Relay

    /// - Parameter connectTimeout: How long the handshake may take before connecting fails.
    public init(urlRequest: URLRequest, connectTimeout: TimeInterval = 30, maximumMessageSize: Int = 64 << 20) {
        var request = urlRequest
        // The request timeout would also end an idle connection; the handshake has its own below.
        request.timeoutInterval = 7 * 24 * 3600
        self.urlRequest = request

        let relay = Relay(connectTimeout: connectTimeout)
        self.relay = relay
        events = AsyncStream(unfolding: { await relay.nextEvent() }, onCancel: { relay.dispose() })

        task = WebSocketSessionDelegate.shared.makeTask(with: request, relay: relay)
        task.maximumMessageSize = maximumMessageSize
        relay.attach(task)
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

/// Reuses CFNetwork's session state while routing callbacks to the task that generated them.
private final class WebSocketSessionDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let shared = WebSocketSessionDelegate()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 7 * 24 * 3600
        config.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: config, delegate: shared, delegateQueue: nil)
    }()

    private let lock = NSLock()
    private var relays: [Int: Relay] = [:]

    func makeTask(with request: URLRequest, relay: Relay) -> URLSessionWebSocketTask {
        let task = Self.session.webSocketTask(with: request)
        lock.withLock { relays[task.taskIdentifier] = relay }
        return task
    }

    func removeRelay(for task: URLSessionWebSocketTask) {
        lock.withLock { _ = relays.removeValue(forKey: task.taskIdentifier) }
    }

    private func relay(for task: URLSessionWebSocketTask) -> Relay? {
        lock.withLock { relays[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        relay(for: webSocketTask)?.didOpen(webSocketTask, subprotocol: `protocol`)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        relay(for: webSocketTask)?.didClose(code: closeCode, reason: reason)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let webSocketTask = task as? URLSessionWebSocketTask else { return }
        relay(for: webSocketTask)?.didComplete(webSocketTask, error: error)
    }
}

/// Per-task receive loop. Delivers each event once, in order.
private final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private let connectTimeout: TimeInterval
    private var events = WebSocketEventBuffer()
    private var task: URLSessionWebSocketTask?
    private var isStarted = false
    private var isOpen = false
    private var isReceivePaused = false
    private var timeoutTask: Task<Void, Never>?

    init(connectTimeout: TimeInterval) {
        self.connectTimeout = connectTimeout
    }

    func nextEvent() async -> WebSocketEvent? {
        await withCheckedContinuation { continuation in
            let resumed: URLSessionWebSocketTask? = lock.withLock {
                events.next(continuation)
                guard isReceivePaused, !events.isFinished, events.acceptsMore else { return nil }
                isReceivePaused = false
                return task
            }
            if let resumed { receiveNext(resumed) }
        }
    }

    func attach(_ task: URLSessionWebSocketTask) {
        lock.withLock { self.task = task }
    }

    func start() -> URLSessionWebSocketTask? {
        lock.withLock {
            guard let task, !isStarted, !events.isFinished else { return nil }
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

    private func receive(_ payload: WebSocketPayload) -> Bool {
        let bytes = payload.byteCount
        return lock.withLock {
            guard !events.isFinished else { return false }
            events.append(.received(payload), bytes: bytes)
            // Only one receive is outstanding. It can take the queue above the byte limit by
            // at most one message before reads pause until the consumer catches up.
            isReceivePaused = !events.acceptsMore
            return !isReceivePaused
        }
    }

    private struct Teardown {
        var task: URLSessionWebSocketTask?
        var timer: Task<Void, Never>?

        func cancel() {
            timer?.cancel()
            if let task {
                WebSocketSessionDelegate.shared.removeRelay(for: task)
                task.cancel()
            }
        }
    }

    @discardableResult
    private func finish(_ event: WebSocketEvent, onlyBeforeOpen: Bool = false) -> Bool {
        let teardown: Teardown? = lock.withLock {
            guard !events.isFinished, !onlyBeforeOpen || !isOpen else { return nil }
            return finishWhileLocked(event)
        }
        teardown?.cancel()
        return teardown != nil
    }

    private func finishWhileLocked(_ event: WebSocketEvent) -> Teardown {
        events.finish(with: event)
        defer { task = nil; timeoutTask = nil }
        return Teardown(task: task, timer: timeoutTask)
    }

    private func receiveNext(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak task] result in
            guard let self, let task else { return }
            switch result {
            case .success(.string(let text)):
                if self.receive(.text(text)) { self.receiveNext(task) }
            case .success(.data(let data)):
                if self.receive(.binary(data)) { self.receiveNext(task) }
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

    func didOpen(_ task: URLSessionWebSocketTask, subprotocol: String?) {
        let event = WebSocketEvent.opened(handshake: WebSocketHandshake(task.response), subprotocol: subprotocol)
        let opened = lock.withLock {
            guard !events.isFinished else { return false }
            isOpen = true
            timeoutTask?.cancel()
            timeoutTask = nil
            events.append(event, bytes: 0)
            return true
        }
        if opened { receiveNext(task) }
    }

    func didClose(code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        finish(.closed(code: code.rawValue, reason: Self.reason(reason)))
    }

    func didComplete(_ task: URLSessionWebSocketTask, error: Error?) {
        if task.closeCode != .invalid {
            finish(.closed(code: task.closeCode.rawValue, reason: Self.reason(task.closeReason)))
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
