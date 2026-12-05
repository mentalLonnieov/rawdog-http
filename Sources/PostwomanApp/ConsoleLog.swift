import Foundation
import Observation
import PostwomanCore

/// One sent request as the console shows it: what went out, what came back and how the network behaved.
struct ConsoleEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    /// The request as edited, kept for "Copy as cURL" and "Open in New Tab".
    let request: APIRequest
    let variables: [String: String]
    let response: HTTPResponse
    /// Original response body size when `response.bodyData` was cut to `ConsoleLog.maxBodyBytes`.
    let truncatedResponseBytes: Int?
    let truncatedRequestBytes: Int?

    var method: String { response.sentRequest?.method ?? request.method.rawValue }
    var url: String { response.sentRequest?.url ?? request.url }
    var isFailure: Bool { response.isError || response.statusCode >= 400 }

    /// Headers of the first network hop as actually sent, falling back to the built request's headers.
    var requestHeaders: [KeyValuePair] {
        response.transactions.first?.requestHeaders ?? response.sentRequest?.headers ?? []
    }

    var curlCommand: String {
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

    static let maxEntries = 300
    /// Bodies above this are cut so a few large downloads can't pin hundreds of MB in memory.
    static let maxBodyBytes = 512 * 1024

    func record(request: APIRequest, variables: [String: String], response: HTTPResponse) {
        var response = response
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

        entries.append(ConsoleEntry(
            timestamp: response.receivedAt,
            request: request,
            variables: variables,
            response: response,
            truncatedResponseBytes: truncatedResponse,
            truncatedRequestBytes: truncatedRequest
        ))
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    /// The first `maxBodyBytes`, in a buffer of their own. `prefix` alone returns a slice that
    /// shares, and so keeps alive, the whole original buffer.
    private static func truncated(_ data: Data) -> Data {
        data.prefix(maxBodyBytes).withUnsafeBytes { Data($0) }
    }

    func clear() {
        entries.removeAll()
    }
}
