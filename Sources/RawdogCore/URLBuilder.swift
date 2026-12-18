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

        let authorityEnd = resolvedURL.firstIndex { "/?#".contains($0) } ?? resolvedURL.endIndex
        let authority = resolvedURL[..<authorityEnd]
        if !(authority.hasSuffix(":") && resolvedURL[authorityEnd...].hasPrefix("//")) {
            let host: Substring
            if authority.hasPrefix("["), let end = authority.firstIndex(of: "]") {
                host = authority[...end]
            } else {
                host = authority.prefix { $0 != ":" }
            }
            let local = ["localhost", "127.0.0.1", "0.0.0.0", "[::1]"].contains(host.lowercased())
            resolvedURL = (local ? "http://" : "https://") + resolvedURL
        }

        guard var components = URLComponents(string: resolvedURL),
              let host = components.host, !host.isEmpty else {
            throw URLBuilderError.invalidURL(rawURL)
        }

        var parts: [String] = []
        if let inline = components.percentEncodedQuery, !inline.isEmpty {
            parts.append(inline)
        }

        func append(_ key: String, _ value: String) {
            parts.append("\(encodeQueryComponent(key, isKey: true))=\(encodeQueryComponent(value, isKey: false))")
        }

        for param in queryParams where param.isEnabled {
            let key = VariableResolver.resolve(param.key, variables: variables)
            if key.isEmpty { continue }
            append(key, VariableResolver.resolve(param.value, variables: variables))
        }

        if let auth, auth.type == .apiKey, auth.apiKeyLocation == .queryParam {
            let key = VariableResolver.resolve(auth.apiKeyName, variables: variables)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                append(key, VariableResolver.resolve(auth.apiKeyValue, variables: variables))
            }
        }

        if !parts.isEmpty {
            components.percentEncodedQuery = parts.joined(separator: "&")
        }

        guard let url = components.url else {
            throw URLBuilderError.invalidURL(rawURL)
        }
        return url
    }

    /// Percent-encodes a query key or value for the wire, the way Postman sends what was typed:
    /// characters a query can't hold are encoded, while `%XX` escapes and `+` are left as they are,
    /// so `token=abc%2Bdef` goes out unchanged. `&` (and `=` in a key) would split the pair, so they
    /// are encoded too.
    public static func encodeQueryComponent(_ text: String, isKey: Bool) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: isKey ? "&=" : "&")
        let scalars = Array(text.unicodeScalars)
        var result = ""
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "%", index + 2 < scalars.count,
               scalars[index + 1].properties.isASCIIHexDigit, scalars[index + 2].properties.isASCIIHexDigit {
                result.unicodeScalars.append(contentsOf: scalars[index...index + 2])
                index += 3
                continue
            }
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 {
                    result += String(format: "%%%02X", byte)
                }
            }
            index += 1
        }
        return result
    }

    // MARK: - URL bar ⇄ Params

    /// Rows of the Params table that belong in the URL: enabled ones with a key. Disabled rows and
    /// empty new rows stay in the table only.
    public static func isURLQueryRow(_ row: KeyValuePair) -> Bool {
        row.isEnabled && !row.key.isEmpty
    }

    /// What the URL bar shows: the base URL with the Params table's query, written as the user
    /// would type it (`&` and `#`, and `=` in a key, escaped so it reads back the same).
    public static func displayURL(baseURL: String, queryParams: [KeyValuePair]) -> String {
        let rows = queryParams.filter(isURLQueryRow)
        guard !rows.isEmpty else { return baseURL }
        func escape(_ text: String, isKey: Bool) -> String {
            var escaped = text
                .replacingOccurrences(of: "&", with: "%26")
                .replacingOccurrences(of: "#", with: "%23")
            if isKey { escaped = escaped.replacingOccurrences(of: "=", with: "%3D") }
            return escaped
        }
        let query = rows.map { "\(escape($0.key, isKey: true))=\(escape($0.value, isKey: false))" }.joined(separator: "&")
        return baseURL + (baseURL.contains("?") ? "&" : "?") + query
    }

    /// Whether `text` typed in the URL bar says the same as the request's URL and Params, so the
    /// bar can keep showing exactly what was typed (`?token` rather than `?token=`).
    public static func urlText(_ text: String, matchesBaseURL baseURL: String, queryParams: [KeyValuePair]) -> Bool {
        let split = splitBaseURLAndQueryParams(from: text, decodes: false)
        guard split.baseURL == baseURL else { return false }
        let typed = split.params.filter { !$0.key.isEmpty }.map { [$0.key, $0.value] }
        return typed == queryParams.filter(isURLQueryRow).map { [$0.key, $0.value] }
    }

    /// Applies text typed in the URL bar: the part before `?` becomes the URL, the query replaces
    /// the table's URL rows (each keeps its row's id and note), and disabled rows stay where they are.
    public static func applyURLText(_ text: String, to request: inout APIRequest) {
        let split = splitBaseURLAndQueryParams(from: text, decodes: false)
        request.url = split.baseURL
        request.queryParams = mergeQueryParams(split.params.filter { !$0.key.isEmpty }, into: request.queryParams)
    }

    static func mergeQueryParams(_ parsed: [KeyValuePair], into existing: [KeyValuePair]) -> [KeyValuePair] {
        var pending = parsed[...]
        var result: [KeyValuePair] = []
        for row in existing {
            guard isURLQueryRow(row) else {
                result.append(row)
                continue
            }
            guard let next = pending.popFirst() else { continue }
            var updated = row
            updated.key = next.key
            updated.value = next.value
            result.append(updated)
        }
        result.append(contentsOf: pending)
        return result
    }

    /// Splits query parameters out of a URL string (preserving `{{var}}` placeholders) when pasting a full URL.
    /// With `decodes` false keys and values stay exactly as written, `%XX` escapes included.
    public static func splitBaseURLAndQueryParams(from rawURL: String, decodes: Bool = true) -> (baseURL: String, params: [KeyValuePair]) {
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
            let decodedKey = decodes ? rawKey.removingPercentEncoding ?? rawKey : rawKey
            let decodedValue = decodes ? rawValue.removingPercentEncoding ?? rawValue : rawValue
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
