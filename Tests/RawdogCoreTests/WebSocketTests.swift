import Foundation
import Network
import Testing
@testable import RawdogCore

@Suite("WebSocket handshake request")
struct WebSocketRequestBuilderTests {
    @Test func turnsHTTPSchemesIntoWebSocketSchemes() throws {
        func url(_ raw: String) throws -> String? {
            try WebSocketRequestBuilder.makeURLRequest(from: APIRequest(kind: .webSocket, url: raw)).url?.absoluteString
        }
        #expect(try url("ws://localhost:8080/chat") == "ws://localhost:8080/chat")
        #expect(try url("wss://echo.example.com") == "wss://echo.example.com")
        #expect(try url("https://echo.example.com/socket") == "wss://echo.example.com/socket")
        #expect(try url("http://127.0.0.1:9000") == "ws://127.0.0.1:9000")
        #expect(try url("echo.example.com/ws") == "wss://echo.example.com/ws")
        #expect(try url("localhost:3000") == "ws://localhost:3000")
        #expect(throws: WebSocketRequestBuilder.BuildError.unsupportedScheme("ftp")) {
            try url("ftp://example.com")
        }
    }

    @Test func appliesParamsHeadersAuthAndVariables() throws {
        let request = APIRequest(
            kind: .webSocket,
            method: .post,
            url: "{{host}}/live",
            queryParams: [KeyValuePair(key: "room", value: "{{room}}"), KeyValuePair(key: "off", value: "1", isEnabled: false)],
            headers: [
                KeyValuePair(key: "X-Client", value: "rawdog"),
                KeyValuePair(key: "Sec-WebSocket-Key", value: "copied-from-browser"),
                KeyValuePair(key: "Sec-WebSocket-Protocol", value: "graphql-ws"),
            ],
            body: RequestBody(type: .json, rawText: "{}"),
            auth: AuthConfig(type: .bearer, bearerToken: "{{token}}")
        )
        let built = try WebSocketRequestBuilder.makeURLRequest(
            from: request,
            variables: ["host": "wss://api.example.com", "room": "42", "token": "abc"]
        )
        #expect(built.url?.absoluteString == "wss://api.example.com/live?room=42")
        #expect(built.httpMethod == "GET")
        #expect(built.httpBody == nil)
        #expect(built.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(built.value(forHTTPHeaderField: "X-Client") == "rawdog")
        #expect(built.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == "graphql-ws")
        #expect(built.value(forHTTPHeaderField: "Sec-WebSocket-Key") == nil)
    }

    @Test func resolvesMessageTextAndStripsJSONComments() {
        let json = WebSocketDraft(message: "{\n  // who\n  \"user\": \"{{name}}\"\n}", format: .json)
        #expect(WebSocketRequestBuilder.messageText(json, variables: ["name": "ann"]) == "{\n  \n  \"user\": \"ann\"\n}")
        let text = WebSocketDraft(message: "// not a comment {{name}}", format: .text)
        #expect(WebSocketRequestBuilder.messageText(text, variables: ["name": "ann"]) == "// not a comment ann")
    }

    @Test func oldRequestsDecodeAsHTTP() throws {
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(APIRequest(url: "https://x.dev"))) as! [String: Any]
        legacy.removeValue(forKey: "kind")
        legacy.removeValue(forKey: "webSocket")
        let decoded = try JSONDecoder().decode(APIRequest.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.kind == .http)
        #expect(decoded.webSocket == WebSocketDraft())

        let socket = APIRequest(kind: .webSocket, url: "wss://x.dev", webSocket: WebSocketDraft(message: "hi", format: .json))
        let roundTrip = try JSONDecoder().decode(APIRequest.self, from: JSONEncoder().encode(socket))
        #expect(roundTrip.kind == .webSocket)
        #expect(roundTrip.webSocket == socket.webSocket)
    }
}

@Suite("WebSocket connection", .serialized)
struct WebSocketConnectionTests {
    @Test func bufferPausesForBytesAndKeepsTheTerminalEvent() {
        var buffer = WebSocketEventBuffer()
        let first = WebSocketEvent.received(.text("first"))
        let second = WebSocketEvent.received(.text("second"))
        let close = WebSocketEvent.closed(code: 1000, reason: nil)
        buffer.append(first, bytes: 24 << 20)
        #expect(buffer.acceptsMore)
        buffer.append(second, bytes: 16 << 20)
        #expect(!buffer.acceptsMore)
        buffer.finish(with: close)
        let delivered = [buffer.pop(), buffer.pop(), buffer.pop(), buffer.pop()]
        #expect(delivered == [first, second, close, nil])
    }

    @Test func resumesReadingAfterAConsumerDrainsTheBacklog() async throws {
        let server = try await EchoServer.start()
        defer { server.stop() }
        let url = try #require(URL(string: "ws://127.0.0.1:\(server.port)"))
        let connection = WebSocketConnection(urlRequest: URLRequest(url: url))
        var events = connection.events.makeAsyncIterator()
        connection.connect()
        guard case .opened? = await events.next() else { Issue.record("expected .opened"); return }

        for index in 0..<80 { try await connection.send(.text("\(index)")) }
        // Leave the consumer idle while the server echoes enough messages to fill the queue.
        try await Task.sleep(for: .milliseconds(100))
        for index in 0..<80 {
            #expect(await events.next() == .received(.text("echo: \(index)")))
        }
        connection.close()
        guard case .closed? = await events.next() else { Issue.record("expected .closed"); return }
        #expect(await events.next() == nil)
    }

    @Test func releasingAnUnusedConnectionFinishesItsStream() async throws {
        let url = try #require(URL(string: "ws://localhost"))
        var connection: WebSocketConnection? = WebSocketConnection(urlRequest: URLRequest(url: url))
        var events = try #require(connection?.events).makeAsyncIterator()
        connection = nil
        #expect(await events.next() == .closed(code: 1000, reason: nil))
        #expect(await events.next() == nil)
    }

    @Test func closingOneConnectionLeavesAnotherOpen() async throws {
        let server = try await EchoServer.start()
        defer { server.stop() }
        let url = try #require(URL(string: "ws://127.0.0.1:\(server.port)/echo"))
        let first = WebSocketConnection(urlRequest: URLRequest(url: url))
        let second = WebSocketConnection(urlRequest: URLRequest(url: url))
        var firstEvents = first.events.makeAsyncIterator()
        var secondEvents = second.events.makeAsyncIterator()
        first.connect()
        second.connect()
        guard case .opened? = await firstEvents.next(), case .opened? = await secondEvents.next() else {
            Issue.record("expected both connections to open")
            return
        }

        first.close(code: 1000)
        guard case .closed? = await firstEvents.next() else {
            Issue.record("expected the first connection to close")
            return
        }
        #expect(await firstEvents.next() == nil)

        try await second.send(.text("still connected"))
        #expect(await secondEvents.next() == .received(.text("echo: still connected")))
        second.close(code: 1000)
        guard case .closed? = await secondEvents.next() else {
            Issue.record("expected the second connection to close")
            return
        }
        #expect(await secondEvents.next() == nil)
    }

    @Test func echoesTextAndBinaryAndSendsHandshakeHeaders() async throws {
        let server = try await EchoServer.start()
        defer { server.stop() }

        var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(server.port)/echo")!)
        request.setValue("hello", forHTTPHeaderField: "X-Test")
        let connection = WebSocketConnection(urlRequest: request, connectTimeout: 5)
        var events = connection.events.makeAsyncIterator()
        connection.connect()

        guard case .opened(let handshake, _)? = await events.next() else {
            Issue.record("connection did not open"); return
        }
        #expect(handshake?.statusCode == 101)
        #expect(handshake?.headers.contains { $0.key.caseInsensitiveCompare("X-Server") == .orderedSame && $0.value == "echo" } == true)
        #expect(server.receivedHeaders["X-Test"] == "hello")

        try await connection.send(.text("ping me"))
        #expect(await events.next() == .received(.text("echo: ping me")))

        try await connection.send(.binary(Data([1, 2, 3])))
        #expect(await events.next() == .received(.binary(Data([1, 2, 3]))))

        try await connection.ping()

        connection.close(code: 1000, reason: "bye")
        guard case .closed(let code, _)? = await events.next() else {
            Issue.record("connection did not close"); return
        }
        #expect(code == 1000)
        #expect(await events.next() == nil)
    }

    @Test func staysOpenWhileIdle() async throws {
        let server = try await EchoServer.start()
        defer { server.stop() }

        let connection = WebSocketConnection(urlRequest: URLRequest(url: URL(string: "ws://127.0.0.1:\(server.port)")!), connectTimeout: 1)
        var events = connection.events.makeAsyncIterator()
        connection.connect()
        guard case .opened? = await events.next() else { Issue.record("did not open"); return }

        // Longer than the connect timeout: the timer must not fire on an open connection.
        try await Task.sleep(for: .seconds(1.6))
        try await connection.send(.text("still here"))
        #expect(await events.next() == .received(.text("echo: still here")))
        connection.close()
    }

    @Test func reportsWhenTheServerCloses() async throws {
        let server = try await EchoServer.start()
        defer { server.stop() }

        let connection = WebSocketConnection(urlRequest: URLRequest(url: URL(string: "ws://127.0.0.1:\(server.port)")!), connectTimeout: 5)
        var events = connection.events.makeAsyncIterator()
        connection.connect()
        guard case .opened? = await events.next() else { Issue.record("did not open"); return }

        try await connection.send(.text("close"))
        guard case .closed(let code, let reason)? = await events.next() else {
            Issue.record("expected the server to close"); return
        }
        #expect(code == 4001)
        #expect(reason == "asked to")
    }

    @Test func reportsARefusedUpgrade() async throws {
        let server = try await PlainHTTPServer.start(response: "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer\r\nContent-Length: 0\r\n\r\n")
        defer { server.cancel() }

        let connection = WebSocketConnection(urlRequest: URLRequest(url: URL(string: "ws://127.0.0.1:\(server.port!.rawValue)")!), connectTimeout: 5)
        var events = connection.events.makeAsyncIterator()
        let started = ContinuousClock.now
        connection.connect()
        guard case .failed(let message, let handshake)? = await events.next() else {
            Issue.record("expected the connection to fail"); return
        }
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(message.contains("401"))
        #expect(handshake?.statusCode == 401)
        #expect(await events.next() == nil)
    }

    @Test func failsWhenNothingListens() async throws {
        // Grab a free port, then close it so the connection is refused.
        let server = try await EchoServer.start()
        let port = server.port
        server.stop()
        try await Task.sleep(for: .milliseconds(100))

        let connection = WebSocketConnection(urlRequest: URLRequest(url: URL(string: "ws://127.0.0.1:\(port)")!), connectTimeout: 5)
        var events = connection.events.makeAsyncIterator()
        connection.connect()
        guard case .failed? = await events.next() else {
            Issue.record("expected the connection to fail"); return
        }
    }

    @Test func closingBeforeItOpensEndsTheStream() async throws {
        // 10.255.255.1 is unroutable, so the handshake never completes.
        let connection = WebSocketConnection(urlRequest: URLRequest(url: URL(string: "ws://10.255.255.1:81")!), connectTimeout: 10)
        var events = connection.events.makeAsyncIterator()
        connection.connect()
        connection.close()
        guard case .closed? = await events.next() else {
            Issue.record("expected .closed"); return
        }
        #expect(await events.next() == nil)
    }
}

/// A local WebSocket server on Network.framework: replies "echo: <text>" to text, echoes binary,
/// and closes with 4001 when it receives "close".
private final class EchoServer: @unchecked Sendable {
    private(set) var listener: NWListener!
    private let queue = DispatchQueue(label: "EchoServer")
    private let lock = NSLock()
    private var headers: [String: String] = [:]
    private var connections: [NWConnection] = []

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var receivedHeaders: [String: String] { lock.withLock { headers } }

    private init() {}

    static func start() async throws -> EchoServer {
        let server = EchoServer()
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.setClientRequestHandler(server.queue) { _, additionalHeaders in
            server.lock.withLock {
                for (name, value) in additionalHeaders { server.headers[name] = value }
            }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil, additionalHeaders: [("X-Server", "echo")])
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let listener = try NWListener(using: parameters, on: .any)
        server.listener = listener

        listener.newConnectionHandler = { connection in
            server.lock.withLock { server.connections.append(connection) }
            connection.start(queue: server.queue)
            server.receive(on: connection)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = LockedFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.set() { continuation.resume() }
                case .failed(let error):
                    if resumed.set() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: server.queue)
        }
        return server
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text:
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if text == "close" {
                    let close = NWProtocolWebSocket.Metadata(opcode: .close)
                    close.closeCode = .privateCode(4001)
                    self.send(Data("asked to".utf8), metadata: close, on: connection)
                    return
                }
                self.send(Data("echo: \(text)".utf8), metadata: NWProtocolWebSocket.Metadata(opcode: .text), on: connection)
            case .binary:
                self.send(data ?? Data(), metadata: NWProtocolWebSocket.Metadata(opcode: .binary), on: connection)
            default:
                break
            }
            self.receive(on: connection)
        }
    }

    private func send(_ data: Data, metadata: NWProtocolWebSocket.Metadata, on connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}

/// Answers every connection with one canned HTTP response, so the upgrade is refused.
private enum PlainHTTPServer {
    static func start(response: String) async throws -> NWListener {
        let queue = DispatchQueue(label: "PlainHTTPServer")
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = LockedFlag()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if resumed.set() { continuation.resume() }
                case .failed(let error): if resumed.set() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return listener
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    /// Sets the flag; true only for the first call.
    func set() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }
}
