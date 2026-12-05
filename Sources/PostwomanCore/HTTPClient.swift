import Foundation

public protocol HTTPTransport: Sendable {
    func send(request: APIRequest, variables: [String: String]) async -> HTTPResponse
}

public final class HTTPClient: HTTPTransport, Sendable {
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

    public func send(request: APIRequest, variables: [String: String] = [:]) async -> HTTPResponse {
        let clock = ContinuousClock()
        let start = clock.now

        do {
            let urlRequest = try buildURLRequest(from: request, variables: variables)
            let delegate = RedirectDelegate(followRedirects: request.followRedirects)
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
                    errorMessage: "Received non-HTTP response."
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
                finalURL: httpResponse.url?.absoluteString
            )
        } catch is CancellationError {
            let elapsed = start.duration(to: clock.now)
            return HTTPResponse(
                durationMs: durationInMilliseconds(elapsed),
                errorMessage: "Request cancelled."
            )
        } catch let error as URLError where error.code == .cancelled {
            let elapsed = start.duration(to: clock.now)
            return HTTPResponse(
                durationMs: durationInMilliseconds(elapsed),
                errorMessage: "Request cancelled."
            )
        } catch {
            let elapsed = start.duration(to: clock.now)
            return HTTPResponse(
                durationMs: durationInMilliseconds(elapsed),
                errorMessage: error.localizedDescription
            )
        }
    }

    public func buildURLRequest(from request: APIRequest, variables: [String: String] = [:]) throws -> URLRequest {
        let url = try URLBuilder.buildURL(
            rawURL: request.url,
            queryParams: request.queryParams,
            auth: request.auth,
            variables: variables
        )

        var urlRequest = URLRequest(url: url, timeoutInterval: max(1, request.timeoutSeconds))
        urlRequest.httpMethod = request.method.rawValue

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
        }

        // Apply Auth headers
        applyAuthHeaders(request.auth, to: &urlRequest, variables: variables)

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

        return urlRequest
    }

    private func applyAuthHeaders(
        _ auth: AuthConfig,
        to urlRequest: inout URLRequest,
        variables: [String: String]
    ) {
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
            guard auth.apiKeyLocation == .header else { return }
            let key = VariableResolver.resolve(auth.apiKeyName, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = VariableResolver.resolve(auth.apiKeyValue, variables: variables)
            if !key.isEmpty {
                urlRequest.setValue(value, forHTTPHeaderField: key)
            }
        }
    }

    private func applyBody(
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
            var components = URLComponents()
            components.queryItems = body.formFields
                .filter { $0.isEnabled && !$0.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map {
                    URLQueryItem(
                        name: VariableResolver.resolve($0.key, variables: variables),
                        value: VariableResolver.resolve($0.value, variables: variables)
                    )
                }
            let encoded = components.percentEncodedQuery ?? ""
            urlRequest.httpBody = encoded.data(using: .utf8)
            if !hasExplicitContentType {
                urlRequest.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }

        case .multipart:
            let boundary = "PostwomanBoundary-\(UUID().uuidString)"
            var data = Data()
            for field in body.multipartFields where field.isEnabled {
                let name = VariableResolver.resolve(field.key, variables: variables)
                if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                data.append(Data("--\(boundary)\r\n".utf8))
                switch field.kind {
                case .text:
                    let value = VariableResolver.resolve(field.value, variables: variables)
                    data.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
                    data.append(Data("\(value)\r\n".utf8))
                case .file:
                    let path = VariableResolver.resolve(field.value, variables: variables)
                    let fileURL = URL(fileURLWithPath: path)
                    let fileName = fileURL.lastPathComponent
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

    private func durationInMilliseconds(_ duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1_000_000_000_000_000.0
    }
}

/// Per-task delegate: applies the request's redirect policy and carries cookies set by
/// intermediate redirect responses into the next hop (the shared session has no cookie storage).
private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let followRedirects: Bool
    private let lock = NSLock()
    private var chainCookies: [HTTPCookie] = []

    init(followRedirects: Bool) {
        self.followRedirects = followRedirects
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
        guard let responseURL = response.url, let nextURL = request.url else {
            completionHandler(request)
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
            completionHandler(request)
            return
        }

        var next = request
        let chainHeader = HTTPCookie.requestHeaderFields(with: matching)["Cookie"] ?? ""
        // Base on the user's original Cookie header so earlier hops' cookies aren't appended twice.
        if let existing = task.originalRequest?.value(forHTTPHeaderField: "Cookie"), !existing.isEmpty {
            next.setValue("\(existing); \(chainHeader)", forHTTPHeaderField: "Cookie")
        } else {
            next.setValue(chainHeader, forHTTPHeaderField: "Cookie")
        }
        completionHandler(next)
    }

    private static func cookie(_ cookie: HTTPCookie, matches url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if let expires = cookie.expiresDate, expires < Date() { return false }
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
        return path.hasPrefix(cookie.path)
    }
}
