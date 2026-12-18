import Foundation
import Observation
import RawdogCore

/// One sent request as the console shows it: what went out, what came back and how the network behaved.
struct ConsoleEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    /// The request as edited, kept for "Copy as cURL" and "Open in New Tab".
    let request: APIRequest?
    let variables: [String: String]
    let response: HTTPResponse
    /// Original response body size when `response.bodyData` was cut to `ConsoleLog.maxBodyBytes`.
    let truncatedResponseBytes: Int?
    let truncatedRequestBytes: Int?
    /// `console.*` output, tests and errors of the request's scripts.
    let scripts: ScriptReport
    let method: String
    let url: String
    let isFailure: Bool
    let detailsWereOmitted: Bool
    let byteCount: Int

    /// Headers of the first network hop as actually sent, falling back to the built request's headers.
    var requestHeaders: [KeyValuePair] {
        response.transactions.first?.requestHeaders ?? response.sentRequest?.headers ?? []
    }

    func curlCommand(for request: APIRequest) -> String {
        CurlConverter.toCurl(request, variables: variables, resolveVariables: true)
    }
}

enum ConsoleFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case errors = "Errors"

    var id: String { rawValue }
}

/// In-memory log of the session's requests (like Postman's console; not persisted).
@Observable
@MainActor
final class ConsoleLog {
    /// Oldest first, so the newest entry is at the bottom like a terminal.
    private(set) var entries: [ConsoleEntry] = []
    @ObservationIgnored private var retainedBytes = 0

    static let maxEntries = 300
    static let maxRetainedBytes = 32 * 1024 * 1024
    /// Bodies above this are cut so a few large downloads can't pin hundreds of MB in memory.
    static let maxBodyBytes = 512 * 1024
    /// Script output kept per entry, in characters, for the same reason.
    static let maxScriptOutputCharacters = 256 * 1024

    func record(request: APIRequest, variables: [String: String], response: HTTPResponse, scripts: ScriptReport = ScriptReport()) {
        var response = response
        var url = response.sentRequest?.url ?? request.url
        var method = response.sentRequest?.method ?? request.method.rawValue
        let isFailure = response.isError || response.statusCode >= 400
            || !scripts.errors.isEmpty || scripts.tests.contains(where: { $0.status == .failed })
        var truncatedResponse: Int?
        var truncatedRequest: Int?

        if response.bodyData.count > Self.maxBodyBytes {
            truncatedResponse = response.bodyData.count
            response.bodyData = Self.truncated(response.bodyData)
        }
        if let body = response.sentRequest?.body, body.count > Self.maxBodyBytes {
            truncatedRequest = body.count
            response.sentRequest?.body = Self.truncated(body)
        }

        var scripts = scripts
        Self.truncateLogs(&scripts)
        var detailsWereOmitted = false
        let entryOverhead = MemoryLayout<ConsoleEntry>.stride
        var byteCount = entryOverhead + Self.responseBytes(response) + Self.scriptBytes(scripts)
            + url.utf8.count + method.utf8.count
        if byteCount > Self.maxRetainedBytes {
            detailsWereOmitted = true
            url = Self.summaryText(url)
            method = Self.summaryText(method)
            response.statusText = Self.summaryText(response.statusText)
            response.errorMessage = response.errorMessage.map(Self.summaryText)
            response.finalURL = response.finalURL.map(Self.summaryText)
            response.headers = []
            response.transactions = []
            if let body = response.sentRequest?.body {
                response.sentRequest = SentRequest(method: method, url: url, body: body)
            } else {
                response.sentRequest = nil
            }
            scripts = ScriptReport()
            byteCount = entryOverhead + Self.responseBytes(response) + url.utf8.count + method.utf8.count
        }

        let replayBytes = Self.requestBytes(request) + variables.reduce(0) {
            $0 + $1.key.utf8.count + $1.value.utf8.count + 2 * MemoryLayout<String>.stride
        }
        let canReplay = replayBytes <= Self.maxRetainedBytes - byteCount
        if canReplay { byteCount += replayBytes }

        var discarded = 0
        while discarded < entries.count,
              entries.count - discarded >= Self.maxEntries || retainedBytes > Self.maxRetainedBytes - byteCount {
            retainedBytes -= entries[discarded].byteCount
            discarded += 1
        }
        if discarded > 0 { entries.removeFirst(discarded) }
        entries.append(ConsoleEntry(
            timestamp: response.receivedAt,
            request: canReplay ? request : nil,
            variables: canReplay ? variables : [:],
            response: response,
            truncatedResponseBytes: truncatedResponse,
            truncatedRequestBytes: truncatedRequest,
            scripts: scripts,
            method: method,
            url: url,
            isFailure: isFailure,
            detailsWereOmitted: detailsWereOmitted,
            byteCount: byteCount
        ))
        retainedBytes += byteCount
    }

    // Account for retained buffers and the array elements that hold them without serializing entries.
    private static func pairBytes(_ pairs: [KeyValuePair]) -> Int {
        pairs.reduce(pairs.count * MemoryLayout<KeyValuePair>.stride) {
            $0 + $1.key.utf8.count + $1.value.utf8.count + $1.note.utf8.count
        }
    }

    private static func requestBytes(_ request: APIRequest) -> Int {
        let auth = request.auth
        let multipartBytes = request.body.multipartFields.reduce(0) {
            $0 + MemoryLayout<MultipartField>.stride + $1.key.utf8.count + $1.value.utf8.count
        }
        return stringBytes(request.name, request.url, request.body.rawText, auth.bearerToken,
                           auth.basicUsername, auth.basicPassword, auth.apiKeyName, auth.apiKeyValue,
                           request.scripts.preRequest, request.scripts.postResponse, request.webSocket.message)
            + pairBytes(request.queryParams) + pairBytes(request.headers)
            + pairBytes(request.body.formFields) + multipartBytes
    }

    private static func responseBytes(_ response: HTTPResponse) -> Int {
        var bytes = response.bodyData.count + pairBytes(response.headers)
            + stringBytes(response.statusText, response.finalURL, response.errorMessage)
        if let request = response.sentRequest {
            bytes += (request.body?.count ?? 0) + pairBytes(request.headers) + stringBytes(request.method, request.url)
        }
        for hop in response.transactions {
            bytes += MemoryLayout<NetworkTransaction>.stride + pairBytes(hop.requestHeaders)
                + stringBytes(hop.method, hop.url, hop.remoteAddress, hop.localAddress, hop.networkProtocol, hop.tlsVersion)
        }
        return bytes
    }

    private static func scriptBytes(_ report: ScriptReport) -> Int {
        let logs = report.logs.reduce(report.logs.count * MemoryLayout<ScriptLogEntry>.stride) {
            $0 + stringBytes($1.message, $1.source)
        }
        let tests = report.tests.reduce(report.tests.count * MemoryLayout<ScriptTestResult>.stride) {
            $0 + stringBytes($1.name, $1.source, $1.message)
        }
        let errors = report.errors.reduce(report.errors.count * MemoryLayout<ScriptError>.stride) {
            $0 + stringBytes($1.message, $1.source)
        }
        return logs + tests + errors
    }

    private static func stringBytes(_ strings: String?...) -> Int {
        strings.reduce(0) { $0 + ($1?.utf8.count ?? 0) }
    }

    private static func summaryText(_ text: String) -> String {
        let limit = 4 * 1024
        guard text.utf8.count > limit else { return text }
        return String(decoding: text.utf8.prefix(limit), as: UTF8.self) + "…"
    }

    /// Keeps the first messages up to `maxScriptOutputCharacters`, then notes how many were left out.
    private static func truncateLogs(_ report: inout ScriptReport) {
        var total = 0
        guard let cut = report.logs.firstIndex(where: { log in
            total += log.message.utf16.count
            return total > maxScriptOutputCharacters
        }) else { return }
        let dropped = report.logs.count - cut
        let last = report.logs[cut]
        report.logs.removeSubrange(cut...)
        report.logs.append(ScriptLogEntry(
            level: .warn,
            message: "\(dropped) more console message\(dropped == 1 ? "" : "s") not shown: the Console keeps up to 256 KB of script output per request.",
            source: last.source,
            phase: last.phase
        ))
    }

    /// The first `maxBodyBytes`, in a buffer of their own. `prefix` alone returns a slice that
    /// shares, and so keeps alive, the whole original buffer.
    private static func truncated(_ data: Data) -> Data {
        data.prefix(maxBodyBytes).withUnsafeBytes { Data($0) }
    }

    func clear() {
        entries.removeAll()
        retainedBytes = 0
    }
}
