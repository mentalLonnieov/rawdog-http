import Foundation

/// Which headers may follow a redirect. Credentials go only to the origin (scheme, host and port)
/// the request was sent to: a redirect to another site, or from https to http, drops them, the way
/// browsers and curl treat Authorization and cookies.
enum RedirectPolicy {
    /// Always sent to the request's own origin only.
    static let alwaysSensitive: Set<String> = ["authorization", "proxy-authorization", "cookie"]

    /// Header names holding one of these are taken for credentials (`X-API-Key`, `session-key`,
    /// `X-Auth-Token`, `X-CSRF-Token`…).
    static let sensitiveNameFragments = [
        "auth", "token", "secret", "session", "passw", "cookie", "key", "credential", "signature",
        "csrf", "xsrf", "jwt",
    ]

    static func looksSensitive(_ headerName: String) -> Bool {
        let name = headerName.lowercased()
        return sensitiveNameFragments.contains { name.contains($0) }
    }

    /// Lowercased names of the request's headers that carry credentials: the standard ones, the
    /// API key header of its auth, every header that uses a secret variable, and every header whose
    /// name looks like a credential's.
    static func sensitiveHeaderNames(
        for request: APIRequest,
        variables: [String: String],
        secretNames: Set<String>
    ) -> Set<String> {
        var names = alwaysSensitive
        if request.auth.type == .apiKey, request.auth.apiKeyLocation == .header {
            let key = VariableResolver.resolve(request.auth.apiKeyName, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { names.insert(key.lowercased()) }
        }
        for header in request.headers where header.isEnabled {
            let key = VariableResolver.resolve(header.key, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if looksSensitive(key) || (!secretNames.isEmpty &&
                (!secretNames.isDisjoint(with: VariableResolver.extractVariableNames(from: header.key)) ||
                 !secretNames.isDisjoint(with: VariableResolver.extractVariableNames(from: header.value)))) {
                names.insert(key.lowercased())
            }
        }
        return names
    }

    /// Lowercased names of the credential headers among `headers`, for requests that come with no
    /// `APIRequest` behind them (`pm.sendRequest`).
    static func sensitiveHeaderNames(in headers: [String: String]) -> Set<String> {
        alwaysSensitive.union(headers.keys.filter(looksSensitive).map { $0.lowercased() })
    }

    static func isSameOrigin(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b,
              let schemeA = a.scheme?.lowercased(), let schemeB = b.scheme?.lowercased(),
              let hostA = a.host?.lowercased(), let hostB = b.host?.lowercased() else { return false }
        return schemeA == schemeB && hostA == hostB && effectivePort(a) == effectivePort(b)
    }

    private static func effectivePort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http", "ws": return 80
        case "https", "wss": return 443
        default: return nil
        }
    }

    /// The request for the next hop of a redirect: the sensitive headers carry the values of the
    /// original request when the hop goes back to the original origin, and are dropped anywhere else.
    static func request(
        _ next: URLRequest,
        redirectedFrom original: URLRequest,
        sensitiveHeaders: Set<String>
    ) -> URLRequest {
        var result = next
        for key in (next.allHTTPHeaderFields ?? [:]).keys where sensitiveHeaders.contains(key.lowercased()) {
            result.setValue(nil, forHTTPHeaderField: key)
        }
        if isSameOrigin(original.url, next.url) {
            for (key, value) in original.allHTTPHeaderFields ?? [:] where sensitiveHeaders.contains(key.lowercased()) {
                result.setValue(value, forHTTPHeaderField: key)
            }
        }
        return result
    }
}
