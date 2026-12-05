import Foundation

public enum URLBuilderError: Error, LocalizedError, Sendable {
    case emptyURL
    case invalidURL(String)

    public var errorDescription: String? {
        switch self {
        case .emptyURL:
            return "URL cannot be empty."
        case .invalidURL(let raw):
            return "Invalid URL: \(raw)"
        }
    }
}

public enum URLBuilder {
    /// Builds a final URL by resolving `{{variables}}` in the raw URL, query params, and optional API key query parameter.
    public static func buildURL(
        rawURL: String,
        queryParams: [KeyValuePair],
        auth: AuthConfig? = nil,
        variables: [String: String] = [:]
    ) throws -> URL {
        var resolvedURL = VariableResolver.resolve(rawURL, variables: variables)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !resolvedURL.isEmpty else {
            throw URLBuilderError.emptyURL
        }

        if !resolvedURL.contains("://") {
            if resolvedURL.lowercased().hasPrefix("localhost") ||
                resolvedURL.hasPrefix("127.0.0.1") ||
                resolvedURL.hasPrefix("0.0.0.0") ||
                resolvedURL.hasPrefix("[::1]") {
                resolvedURL = "http://\(resolvedURL)"
            } else {
                resolvedURL = "https://\(resolvedURL)"
            }
        }

        guard var components = URLComponents(string: resolvedURL) else {
            throw URLBuilderError.invalidURL(resolvedURL)
        }

        var items = components.queryItems ?? []

        for param in queryParams where param.isEnabled {
            let key = VariableResolver.resolve(param.key, variables: variables)
            if key.isEmpty { continue }
            let value = VariableResolver.resolve(param.value, variables: variables)
            items.append(URLQueryItem(name: key, value: value))
        }

        if let auth, auth.type == .apiKey, auth.apiKeyLocation == .queryParam {
            let key = VariableResolver.resolve(auth.apiKeyName, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                let value = VariableResolver.resolve(auth.apiKeyValue, variables: variables)
                items.append(URLQueryItem(name: key, value: value))
            }
        }

        if !items.isEmpty {
            components.queryItems = items
        }

        guard let url = components.url else {
            throw URLBuilderError.invalidURL(resolvedURL)
        }
        return url
    }

    /// Splits query parameters out of a URL string (preserving `{{var}}` placeholders) when pasting a full URL.
    public static func splitBaseURLAndQueryParams(from rawURL: String) -> (baseURL: String, params: [KeyValuePair]) {
        guard let questionMarkIndex = rawURL.firstIndex(of: "?") else {
            return (rawURL, [])
        }
        let base = String(rawURL[..<questionMarkIndex])
        let afterQuestion = String(rawURL[rawURL.index(after: questionMarkIndex)...])
        let queryPart: String
        if let hashIndex = afterQuestion.firstIndex(of: "#") {
            queryPart = String(afterQuestion[..<hashIndex])
        } else {
            queryPart = afterQuestion
        }

        let pairs = queryPart.split(separator: "&", omittingEmptySubsequences: true).map { segment -> KeyValuePair in
            let parts = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(parts[0])
            let rawValue = parts.count > 1 ? String(parts[1]) : ""
            let decodedKey = rawKey.removingPercentEncoding ?? rawKey
            let decodedValue = rawValue.removingPercentEncoding ?? rawValue
            return KeyValuePair(key: decodedKey, value: decodedValue, isEnabled: true)
        }
        return (base, pairs)
    }

    /// Preview URL string showing resolved variables and query params without throwing.
    public static func previewURLString(
        rawURL: String,
        queryParams: [KeyValuePair],
        auth: AuthConfig? = nil,
        variables: [String: String] = [:]
    ) -> String {
        if let url = try? buildURL(rawURL: rawURL, queryParams: queryParams, auth: auth, variables: variables) {
            return url.absoluteString
        }
        return VariableResolver.resolve(rawURL, variables: variables)
    }
}
