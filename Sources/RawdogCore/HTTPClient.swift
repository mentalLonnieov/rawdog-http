import Foundation

public protocol HTTPTransport: Sendable {
    /// `secretNames` are the variables marked secret: headers that use them are not sent on to
    /// another site when the request is redirected.
    func send(request: APIRequest, variables: [String: String], secretNames: Set<String>) async -> HTTPResponse
}

public final class HTTPClient: HTTPTransport, Sendable {
    private static let formCharacters = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*-._")

    /// One long-lived session for the whole app.
    ///
    /// Creating a `URLSession` per request leaks ~30 KB of CFNetwork state per request
    /// (even after `invalidateAndCancel`) and defeats connection reuse (new TCP/TLS handshake
    /// every time). Per-request behaviour (redirect policy, cookies across a redirect chain,
    /// overall timeout) is handled per task instead.
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        // Cookies must not leak between requests (same as the old per-request ephemeral session);
        // cookies set during a redirect chain are carried over by `RedirectDelegate`.
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Per-request limits are enforced in `send`; keep the session-level ones out of the way.
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(
        request: APIRequest,
        variables: [String: String] = [:],
        secretNames: Set<String> = []
    ) async -> HTTPResponse {
        let clock = ContinuousClock()
        let start = clock.now

        var sentRequest: SentRequest?
        var redirectDelegate: RedirectDelegate?

        do {
            try Task.checkCancellation()
            let (urlRequest, sensitiveHeaders) = try Self.prepareURLRequest(
                from: request, variables: variables, trackingSecrets: secretNames
            )
            let delegate = RedirectDelegate(followRedirects: request.followRedirects, sensitiveHeaders: sensitiveHeaders)
            redirectDelegate = delegate
            sentRequest = SentRequest(urlRequest)
            let session = self.session
            // Idle timeout comes from `urlRequest.timeoutInterval`; this caps the whole transfer.
            let overallTimeout = max(5, request.timeoutSeconds * 2)

            let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
                group.addTask {
                    try await session.data(for: urlRequest, delegate: delegate)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(overallTimeout))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw URLError(.unknown) }
                return first
            }
            let elapsed = start.duration(to: clock.now)
            let durationMs = durationInMilliseconds(elapsed)

            guard let httpResponse = response as? HTTPURLResponse else {
                return HTTPResponse(
                    statusCode: 0,
                    statusText: "Unknown Response",
                    headers: [],
                    bodyData: data,
                    durationMs: durationMs,
                    finalURL: response.url?.absoluteString,
                    errorMessage: "Received non-HTTP response.",
                    sentRequest: sentRequest,
                    transactions: delegate.transactions
                )
            }

            let headers: [KeyValuePair] = httpResponse.allHeaderFields
                .compactMap { key, value in
                    guard let k = key as? String else { return nil }
                    return KeyValuePair(key: k, value: "\(value)", isEnabled: true)
                }
                .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }

            let statusText = HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode).capitalized

            return HTTPResponse(
                statusCode: httpResponse.statusCode,
                statusText: statusText,
                headers: headers,
                bodyData: data,
                durationMs: durationMs,
                finalURL: httpResponse.url?.absoluteString,
                sentRequest: sentRequest,
                transactions: delegate.transactions
            )
        } catch is CancellationError {
            return failure("Request cancelled.", since: start, clock: clock, sentRequest: sentRequest, delegate: redirectDelegate)
        } catch let error as URLError where error.code == .cancelled {
            return failure("Request cancelled.", since: start, clock: clock, sentRequest: sentRequest, delegate: redirectDelegate)
        } catch {
            return failure(error.localizedDescription, since: start, clock: clock, sentRequest: sentRequest, delegate: redirectDelegate)
        }
    }

    private func failure(
        _ message: String,
        since start: ContinuousClock.Instant,
        clock: ContinuousClock,
        sentRequest: SentRequest?,
        delegate: RedirectDelegate?
    ) -> HTTPResponse {
        HTTPResponse(
            durationMs: durationInMilliseconds(start.duration(to: clock.now)),
            errorMessage: message,
            sentRequest: sentRequest,
            transactions: delegate?.transactions ?? []
        )
    }

    public func buildURLRequest(from request: APIRequest, variables: [String: String] = [:]) throws -> URLRequest {
        try Self.makeURLRequest(from: request, variables: variables)
    }

    /// The request as it goes on the wire: URL, query, headers, auth and body, variables resolved.
    public static func makeURLRequest(from request: APIRequest, variables: [String: String] = [:]) throws -> URLRequest {
        try prepareURLRequest(from: request, variables: variables, trackingSecrets: nil).request
    }

    static func prepareURLRequest(
        from request: APIRequest,
        variables: [String: String],
        trackingSecrets secretNames: Set<String>?
    ) throws -> (request: URLRequest, sensitiveHeaders: Set<String>) {
        let url = try URLBuilder.buildURL(
            rawURL: request.url,
            queryParams: request.queryParams,
            auth: request.auth,
            variables: variables
        )

        var urlRequest = URLRequest(url: url, timeoutInterval: max(1, request.timeoutSeconds))
        urlRequest.httpMethod = request.method.rawValue
        var sensitiveHeaders = RedirectPolicy.alwaysSensitive

        // Apply user-configured headers
        var hasContentType = false
        for header in request.headers where header.isEnabled {
            let key = VariableResolver.resolve(header.key, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty { continue }
            let value = VariableResolver.resolve(header.value, variables: variables)
            if key.caseInsensitiveCompare("Content-Type") == .orderedSame {
                hasContentType = true
            }
            urlRequest.setValue(value, forHTTPHeaderField: key)
            if let secretNames, RedirectPolicy.isSensitive(header, resolvedKey: key, secretNames: secretNames) {
                sensitiveHeaders.insert(key.lowercased())
            }
        }

        // Apply Auth headers
        if let key = applyAuthHeaders(request.auth, to: &urlRequest, variables: variables), secretNames != nil {
            sensitiveHeaders.insert(key.lowercased())
        }

        // Apply Body (if method typically supports or user explicitly set body)
        if request.method != .get && request.method != .head {
            try applyBody(request.body, hasExplicitContentType: hasContentType, to: &urlRequest, variables: variables)
        } else if request.body.type != .none {
            // Allow body on GET only if user explicitly configured one and it's non-empty
            let hasNonEmptyBody = !request.body.rawText.isEmpty || !request.body.formFields.isEmpty || !request.body.multipartFields.isEmpty
            if hasNonEmptyBody {
                try applyBody(request.body, hasExplicitContentType: hasContentType, to: &urlRequest, variables: variables)
            }
        }

        return (urlRequest, sensitiveHeaders)
    }

    /// Returns the applied API key header name, whose credentials are restricted to the original origin.
    private static func applyAuthHeaders(
        _ auth: AuthConfig,
        to urlRequest: inout URLRequest,
        variables: [String: String]
    ) -> String? {
        switch auth.type {
        case .none:
            break
        case .bearer:
            let token = VariableResolver.resolve(auth.bearerToken, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        case .basic:
            let user = VariableResolver.resolve(auth.basicUsername, variables: variables)
            let pass = VariableResolver.resolve(auth.basicPassword, variables: variables)
            let credentials = "\(user):\(pass)"
            if let data = credentials.data(using: .utf8) {
                urlRequest.setValue("Basic \(data.base64EncodedString())", forHTTPHeaderField: "Authorization")
            }
        case .apiKey:
            guard auth.apiKeyLocation == .header else { return nil }
            let key = VariableResolver.resolve(auth.apiKeyName, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return nil }
            let value = VariableResolver.resolve(auth.apiKeyValue, variables: variables)
            urlRequest.setValue(value, forHTTPHeaderField: key)
            return key
        }
        return nil
    }

    private static func applyBody(
        _ body: RequestBody,
        hasExplicitContentType: Bool,
        to urlRequest: inout URLRequest,
        variables: [String: String]
    ) throws {
        switch body.type {
        case .none:
            break

        case .json:
            let sanitized = JSONFormatter.sanitizeJSONC(body.rawText)
            let resolved = VariableResolver.resolve(sanitized, variables: variables)
            urlRequest.httpBody = resolved.data(using: .utf8)
            if !hasExplicitContentType, let defaultCT = body.type.defaultContentTypeHeader {
                urlRequest.setValue(defaultCT, forHTTPHeaderField: "Content-Type")
            }

        case .raw:
            let resolved = VariableResolver.resolve(body.rawText, variables: variables)
            urlRequest.httpBody = resolved.data(using: .utf8)
            if !hasExplicitContentType, let defaultCT = body.type.defaultContentTypeHeader {
                urlRequest.setValue(defaultCT, forHTTPHeaderField: "Content-Type")
            }

        case .urlEncoded:
            let fields = body.formFields.compactMap { field -> String? in
                guard field.isEnabled else { return nil }
                let name = VariableResolver.resolve(field.key, variables: variables)
                guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let value = VariableResolver.resolve(field.value, variables: variables)
                return "\(encodeFormComponent(name))=\(encodeFormComponent(value))"
            }
            urlRequest.httpBody = Data(fields.joined(separator: "&").utf8)
            if !hasExplicitContentType {
                urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }

        case .multipart:
            let boundary = "RawdogBoundary-\(UUID().uuidString)"
            var data = Data()
            for field in body.multipartFields where field.isEnabled {
                let key = VariableResolver.resolve(field.key, variables: variables)
                if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let name = multipartParameter(key)
                data.append(Data("--\(boundary)\r\n".utf8))
                switch field.kind {
                case .text:
                    let value = VariableResolver.resolve(field.value, variables: variables)
                    data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
                    data.append(Data("\(value)\r\n".utf8))
                case .file:
                    let path = VariableResolver.resolve(field.value, variables: variables)
                    let fileURL = URL(fileURLWithPath: path)
                    let fileName = multipartParameter(fileURL.lastPathComponent)
                    let fileData = try Data(contentsOf: fileURL)
                    data.append(Data("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n".utf8))
                    data.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
                    data.append(fileData)
                    data.append(Data("\r\n".utf8))
                }
            }
            data.append(Data("--\(boundary)--\r\n".utf8))
            urlRequest.httpBody = data
            urlRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        }
    }

    private static func encodeFormComponent(_ value: String) -> String {
        (value.addingPercentEncoding(withAllowedCharacters: formCharacters) ?? value)
            .replacingOccurrences(of: "%20", with: "+")
    }

    /// Encodes characters that would break a quoted disposition parameter.
    private static func multipartParameter(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
            .replacingOccurrences(of: "\\", with: "%5C")
    }

    private func durationInMilliseconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1_000_000_000_000_000.0
    }
}

extension NetworkTransaction {
    /// Network hops from task metrics; hops served from a local cache or never sent are skipped.
    static func from(_ metrics: URLSessionTaskMetrics) -> [NetworkTransaction] {
        metrics.transactionMetrics.compactMap { t in
            guard t.resourceFetchType == .networkLoad else { return nil }
            return NetworkTransaction(
                method: t.request.httpMethod ?? "GET",
                url: t.request.url?.absoluteString ?? "",
                statusCode: (t.response as? HTTPURLResponse)?.statusCode,
                requestHeaders: KeyValuePair.sorted(t.request.allHTTPHeaderFields ?? [:]),
                remoteAddress: t.remoteAddress,
                remotePort: t.remotePort,
                localAddress: t.localAddress,
                networkProtocol: t.networkProtocolName,
                tlsVersion: t.negotiatedTLSProtocolVersion.map(Self.tlsName),
                isReusedConnection: t.isReusedConnection,
                timings: Timings(
                    dnsMs: span(t.domainLookupStartDate, t.domainLookupEndDate),
                    // connectEnd includes the TLS handshake; report TCP connect without it.
                    connectMs: span(t.connectStartDate, t.secureConnectionStartDate ?? t.connectEndDate),
                    tlsMs: span(t.secureConnectionStartDate, t.secureConnectionEndDate),
                    waitingMs: span(t.requestStartDate, t.responseStartDate),
                    downloadMs: span(t.responseStartDate, t.responseEndDate),
                    totalMs: span(t.fetchStartDate, t.responseEndDate)
                )
            )
        }
    }

    private static func span(_ start: Date?, _ end: Date?) -> Double? {
        guard let start, let end else { return nil }
        return max(0, end.timeIntervalSince(start) * 1000)
    }

    private static func tlsName(_ version: tls_protocol_version_t) -> String {
        switch version {
        case .TLSv10: return "TLS 1.0"
        case .TLSv11: return "TLS 1.1"
        case .TLSv12: return "TLS 1.2"
        case .TLSv13: return "TLS 1.3"
        case .DTLSv10: return "DTLS 1.0"
        case .DTLSv12: return "DTLS 1.2"
        @unknown default: return "TLS (0x\(String(version.rawValue, radix: 16)))"
        }
    }
}

/// Per-task delegate: applies the request's redirect policy, keeps credentials from following a
/// redirect to another site, and carries cookies set by intermediate redirect responses into the
/// next hop (the shared session has no cookie storage).
private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let followRedirects: Bool
    /// Lowercased names of the headers that go only to the request's own origin.
    let sensitiveHeaders: Set<String>
    private let lock = NSLock()
    private var chainCookies: [HTTPCookie] = []
    private var collectedTransactions: [NetworkTransaction] = []

    init(followRedirects: Bool, sensitiveHeaders: Set<String>) {
        self.followRedirects = followRedirects
        self.sensitiveHeaders = sensitiveHeaders
    }

    /// Filled in when the task's metrics arrive, which URLSession does before `data(for:)` returns.
    var transactions: [NetworkTransaction] {
        lock.withLock { collectedTransactions }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let hops = NetworkTransaction.from(metrics)
        lock.withLock { collectedTransactions = hops }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard followRedirects else {
            completionHandler(nil)
            return
        }
        // CFNetwork drops Authorization on a redirect to another host but copies every other
        // header, the user's Cookie and an API key included.
        var next = request
        if let original = task.originalRequest {
            next = RedirectPolicy.request(request, redirectedFrom: original, sensitiveHeaders: sensitiveHeaders)
        } else {
            for key in (request.allHTTPHeaderFields ?? [:]).keys where sensitiveHeaders.contains(key.lowercased()) {
                next.setValue(nil, forHTTPHeaderField: key)
            }
        }

        guard let responseURL = response.url, let nextURL = next.url else {
            completionHandler(next)
            return
        }

        let headerFields = response.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            if let key = pair.key as? String { result[key] = "\(pair.value)" }
        }
        let newCookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: responseURL)

        let matching: [HTTPCookie] = lock.withLock {
            for cookie in newCookies {
                chainCookies.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
                chainCookies.append(cookie)
            }
            return chainCookies.filter { Self.cookie($0, matches: nextURL) }
        }

        guard !matching.isEmpty else {
            completionHandler(next)
            return
        }

        let chainHeader = HTTPCookie.requestHeaderFields(with: matching)["Cookie"] ?? ""
        // `RedirectPolicy` has put back the user's own Cookie header (only on the request's own
        // origin) in place of the previous hop's, so earlier hops' cookies aren't appended twice.
        if let existing = next.value(forHTTPHeaderField: "Cookie"), !existing.isEmpty {
            next.setValue("\(existing); \(chainHeader)", forHTTPHeaderField: "Cookie")
        } else {
            next.setValue(chainHeader, forHTTPHeaderField: "Cookie")
        }
        completionHandler(next)
    }

    private static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if let expires = cookie.expiresDate, expires <= Date() { return false }
        if cookie.isSecure && url.scheme?.lowercased() != "https" { return false }

        let domain = cookie.domain.lowercased()
        let domainMatches: Bool
        if domain.hasPrefix(".") {
            let bare = String(domain.dropFirst())
            domainMatches = host == bare || host.hasSuffix(domain)
        } else {
            domainMatches = host == domain
        }
        guard domainMatches else { return false }

        let path = url.path.isEmpty ? "/" : url.path
        return path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
    }
}
