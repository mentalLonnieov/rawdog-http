import Foundation
import Observation
import RawdogCore

/// A line in a WebSocket tab's message log.
struct WebSocketLogEntry: Identifiable, Equatable {
    enum Kind: Equatable {
        case sent
        case received
        /// Connected, disconnected and similar notes from the app.
        case info
        case error
    }

    let id = UUID()
    let kind: Kind
    let payload: WebSocketPayload?
    let note: String?
    let date: Date
    let byteCount: Int

    init(kind: Kind, payload: WebSocketPayload? = nil, note: String? = nil, date: Date = Date()) {
        self.kind = kind
        self.payload = payload
        self.note = note
        self.date = date
        self.byteCount = payload?.byteCount ?? note?.utf8.count ?? 0
    }

    /// What the row shows and what Copy puts on the pasteboard.
    var text: String {
        if let note { return note }
        guard let payload else { return "" }
        return payload.displayText ?? binaryDescription
    }

    var preview: String {
        let prefix: String
        if case .binary? = payload, byteCount > 2_048 {
            prefix = binaryDescription
        } else {
            prefix = String(text.unicodeScalars.prefix(512))
        }
        return prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private var binaryDescription: String {
        "<Binary data: \(ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file))>"
    }

    var isMessage: Bool { kind == .sent || kind == .received }
}

/// One tab's WebSocket connection and everything it sent and received. Kept for the session only.
@Observable
@MainActor
final class WebSocketSession {
    enum Status: Equatable {
        case idle
        case connecting
        case connected(since: Date)
        case disconnected(code: Int, reason: String?)
        case failed(String)

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
    }

    private(set) var status: Status = .idle
    /// Oldest first.
    private(set) var log: [WebSocketLogEntry] = []
    private(set) var expandedEntries: Set<UUID> = []
    private(set) var sentRequest: SentRequest?
    private(set) var handshake: WebSocketHandshake?
    private(set) var subprotocol: String?
    private(set) var sentCount = 0
    private(set) var receivedCount = 0

    /// Called once per connection attempt with its outcome, for the history list.
    @ObservationIgnored var onConnectionResult: ((_ handshake: WebSocketHandshake?, _ error: String?, _ durationMs: Double) -> Void)?

    @ObservationIgnored private var connection: WebSocketConnection?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var logBytes = 0
    /// Messages kept per tab; the oldest go first once there are more.
    private static let logLimit = 2000
    private static let logByteLimit = 64 << 20

    var isActive: Bool {
        switch status {
        case .connecting, .connected: return true
        default: return false
        }
    }

    func connect(_ request: APIRequest, variables: [String: String]) {
        eventsTask?.cancel()
        connection?.close()
        finishConnection()
        sentRequest = nil
        handshake = nil
        subprotocol = nil
        let urlRequest: URLRequest
        do {
            urlRequest = try WebSocketRequestBuilder.makeURLRequest(from: request, variables: variables)
        } catch {
            let message = error.localizedDescription
            status = .failed(message)
            append(WebSocketLogEntry(kind: .error, note: message))
            onConnectionResult?(nil, message, 0)
            return
        }

        let connection = WebSocketConnection(urlRequest: urlRequest, connectTimeout: max(1, request.timeoutSeconds))
        self.connection = connection
        sentRequest = SentRequest(urlRequest)
        status = .connecting
        let url = urlRequest.url?.absoluteString ?? request.url
        append(WebSocketLogEntry(kind: .info, note: "Connecting to \(url)"))
        let started = ContinuousClock.now
        let events = connection.events

        eventsTask = Task { [weak self, weak connection] in
            for await event in events {
                guard let self, let connection, self.connection === connection else { return }
                self.handle(event, started: started)
            }
        }
        connection.connect()
    }

    func disconnect() {
        guard let connection else { return }
        if case .connecting = status {
            // Nothing opened yet: drop it now instead of waiting for the handshake to give up.
            eventsTask?.cancel()
            eventsTask = nil
            self.connection = nil
            connection.close()
            status = .disconnected(code: 1000, reason: nil)
            append(WebSocketLogEntry(kind: .info, note: "Connection cancelled"))
        } else {
            connection.close(code: 1000, reason: nil)
        }
    }

    func send(_ text: String) {
        guard let connection, status.isConnected else { return }
        let payload = WebSocketPayload.text(text)
        Task { [weak self] in
            do {
                try await connection.send(payload)
                guard let self, self.connection === connection else { return }
                self.sentCount += 1
                self.append(WebSocketLogEntry(kind: .sent, payload: payload))
            } catch {
                guard let self, self.connection === connection else { return }
                self.append(WebSocketLogEntry(kind: .error, note: "Couldn't send: \(error.localizedDescription)"))
            }
        }
    }

    func clearLog() {
        log.removeAll()
        expandedEntries.removeAll()
        logBytes = 0
        sentCount = 0
        receivedCount = 0
    }

    func toggleExpanded(_ id: UUID) {
        if !expandedEntries.insert(id).inserted { expandedEntries.remove(id) }
    }

    private func handle(_ event: WebSocketEvent, started: ContinuousClock.Instant) {
        switch event {
        case .opened(let handshake, let subprotocol):
            let elapsedMs = Self.elapsedMilliseconds(since: started)
            self.handshake = handshake
            self.subprotocol = subprotocol
            status = .connected(since: Date())
            let protocolNote = subprotocol.map { " (protocol \($0))" } ?? ""
            append(WebSocketLogEntry(kind: .info, note: "Connected\(protocolNote) in \(Self.format(ms: elapsedMs))"))
            onConnectionResult?(handshake, nil, elapsedMs)

        case .received(let payload):
            receivedCount += 1
            append(WebSocketLogEntry(kind: .received, payload: payload))

        case .closed(let code, let reason):
            let wasConnecting = status == .connecting
            status = .disconnected(code: code, reason: reason)
            let reasonNote = reason.map { ": \($0)" } ?? ""
            append(WebSocketLogEntry(kind: .info, note: "Disconnected (\(code)\(reasonNote))"))
            finishConnection()
            if wasConnecting { onConnectionResult?(nil, reason ?? "Closed before connecting", Self.elapsedMilliseconds(since: started)) }

        case .failed(let message, let handshake):
            let wasConnecting = status == .connecting
            if let handshake { self.handshake = handshake }
            status = .failed(message)
            append(WebSocketLogEntry(kind: .error, note: message))
            finishConnection()
            if wasConnecting { onConnectionResult?(handshake, message, Self.elapsedMilliseconds(since: started)) }
        }
    }

    private func finishConnection() {
        connection = nil
        eventsTask = nil
    }

    private func append(_ entry: WebSocketLogEntry) {
        let retained: WebSocketLogEntry
        if entry.byteCount > Self.logByteLimit {
            retained = WebSocketLogEntry(kind: .info, note: "A message was too large to keep in the log.", date: entry.date)
        } else {
            retained = entry
        }
        var discarded = 0
        while discarded < log.count,
              log.count - discarded >= Self.logLimit || logBytes > Self.logByteLimit - retained.byteCount {
            if expandedEntries.contains(log[discarded].id) { expandedEntries.remove(log[discarded].id) }
            logBytes -= log[discarded].byteCount
            discarded += 1
        }
        if discarded > 0 { log.removeFirst(discarded) }
        log.append(retained)
        logBytes += retained.byteCount
    }

    static func format(ms: Double) -> String {
        ms < 1000 ? String(format: "%.0f ms", ms) : String(format: "%.2f s", ms / 1000)
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }
}
