import Foundation

public enum CurlParseError: Error, LocalizedError, Sendable {
    case emptyInput
    case missingURL

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "cURL command is empty."
        case .missingURL:
            return "Could not find a URL in the cURL command."
        }
    }
}

public enum CurlConverter {
    // MARK: - Export

    public static func toCurl(
        _ request: APIRequest,
        variables: [String: String] = [:],
        resolveVariables: Bool = true
    ) -> String {
        let vars = resolveVariables ? variables : [:]

        let urlString: String = {
            if resolveVariables, let built = try? URLBuilder.buildURL(
                rawURL: request.url,
                queryParams: request.queryParams,
                auth: request.auth,
                variables: vars
            ) {
                return built.absoluteString
            }
            // Keep {{vars}} intact if not resolving
            let base = VariableResolver.resolve(request.url, variables: vars).trimmingCharacters(in: .whitespacesAndNewlines)
            let enabledParams = request.queryParams.filter { $0.isEnabled && !$0.key.isEmpty }
            if enabledParams.isEmpty {
                return base.isEmpty ? "https://example.com" : base
            }
            let queryStr = enabledParams.map { "\(VariableResolver.resolve($0.key, variables: vars))=\(VariableResolver.resolve($0.value, variables: vars))" }.joined(separator: "&")
            let sep = base.contains("?") ? "&" : "?"
            return "\(base)\(sep)\(queryStr)"
        }()

        var lines: [String] = []
        lines.append("curl --request \(request.method.rawValue) '\(shellEscape(urlString))'")

        var hasContentType = false
        for header in request.headers where header.isEnabled {
            let key = VariableResolver.resolve(header.key, variables: vars).trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty { continue }
            let val = VariableResolver.resolve(header.value, variables: vars)
            if key.caseInsensitiveCompare("Content-Type") == .orderedSame {
                hasContentType = true
            }
            lines.append("  --header '\(shellEscape("\(key): \(val)"))'")
        }

        switch request.auth.type {
        case .none:
            break
        case .bearer:
            let token = VariableResolver.resolve(request.auth.bearerToken, variables: vars)
            if !token.isEmpty {
                lines.append("  --header '\(shellEscape("Authorization: Bearer \(token)"))'")
            }
        case .basic:
            let user = VariableResolver.resolve(request.auth.basicUsername, variables: vars)
            let pass = VariableResolver.resolve(request.auth.basicPassword, variables: vars)
            lines.append("  --user '\(shellEscape("\(user):\(pass)"))'")
        case .apiKey:
            if request.auth.apiKeyLocation == .header {
                let key = VariableResolver.resolve(request.auth.apiKeyName, variables: vars)
                let val = VariableResolver.resolve(request.auth.apiKeyValue, variables: vars)
                if !key.isEmpty {
                    lines.append("  --header '\(shellEscape("\(key): \(val)"))'")
                }
            }
        }

        switch request.body.type {
        case .none:
            break
        case .json:
            let sanitized = JSONFormatter.sanitizeJSONC(request.body.rawText)
            let bodyText = VariableResolver.resolve(sanitized, variables: vars)
            if !hasContentType, let defaultCT = request.body.type.defaultContentTypeHeader {
                lines.append("  --header 'Content-Type: \(defaultCT)'")
            }
            if !bodyText.isEmpty {
                lines.append("  --data-raw '\(shellEscape(bodyText))'")
            }
        case .raw:
            let bodyText = VariableResolver.resolve(request.body.rawText, variables: vars)
            if !hasContentType, let defaultCT = request.body.type.defaultContentTypeHeader {
                lines.append("  --header 'Content-Type: \(defaultCT)'")
            }
            if !bodyText.isEmpty {
                lines.append("  --data-raw '\(shellEscape(bodyText))'")
            }
        case .urlEncoded:
            if !hasContentType {
                lines.append("  --header 'Content-Type: application/x-www-form-urlencoded'")
            }
            for field in request.body.formFields where field.isEnabled && !field.key.isEmpty {
                let k = VariableResolver.resolve(field.key, variables: vars)
                let v = VariableResolver.resolve(field.value, variables: vars)
                lines.append("  --data-urlencode '\(shellEscape("\(k)=\(v)"))'")
            }
        case .multipart:
            for field in request.body.multipartFields where field.isEnabled && !field.key.isEmpty {
                let k = VariableResolver.resolve(field.key, variables: vars)
                let v = VariableResolver.resolve(field.value, variables: vars)
                if field.kind == .file {
                    lines.append("  --form '\(shellEscape("\(k)=@\(v)"))'")
                } else {
                    lines.append("  --form '\(shellEscape("\(k)=\(v)"))'")
                }
            }
        }

        return lines.joined(separator: " \\\n")
    }

    private static func shellEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }

    // MARK: - Import / Parse

    public static func parse(_ input: String) throws -> APIRequest {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CurlParseError.emptyInput }

        let tokens = tokenizeShellCommand(trimmed)
        guard !tokens.isEmpty else { throw CurlParseError.emptyInput }

        var method: HTTPMethod?
        var rawURL: String?
        var headers: [KeyValuePair] = []
        var auth = AuthConfig()
        var dataParts: [String] = []
        var urlEncodedParts: [KeyValuePair] = []
        var formParts: [MultipartField] = []
        var forceGet = false

        var index = 0
        if tokens[0].lowercased() == "curl" {
            index = 1
        }

        while index < tokens.count {
            let token = tokens[index]
            switch token {
            case "-X", "--request":
                if index + 1 < tokens.count {
                    index += 1
                    if let parsedMethod = HTTPMethod(rawValue: tokens[index].uppercased()) {
                        method = parsedMethod
                    }
                }
            case "-G", "--get":
                forceGet = true
            case "-H", "--header":
                if index + 1 < tokens.count {
                    index += 1
                    let headerStr = tokens[index]
                    if let colon = headerStr.firstIndex(of: ":") {
                        let k = String(headerStr[..<colon]).trimmingCharacters(in: .whitespaces)
                        let v = String(headerStr[headerStr.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                        if k.caseInsensitiveCompare("Authorization") == .orderedSame,
                           v.lowercased().hasPrefix("bearer ") {
                            auth.type = .bearer
                            auth.bearerToken = String(v.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                        } else {
                            headers.append(KeyValuePair(key: k, value: v, isEnabled: true))
                        }
                    }
                }
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii":
                if index + 1 < tokens.count {
                    index += 1
                    dataParts.append(tokens[index])
                }
            case "--data-urlencode":
                if index + 1 < tokens.count {
                    index += 1
                    let item = tokens[index]
                    let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let k = String(parts[0])
                    let v = parts.count > 1 ? String(parts[1]) : ""
                    urlEncodedParts.append(KeyValuePair(key: k, value: v, isEnabled: true))
                }
            case "-F", "--form":
                if index + 1 < tokens.count {
                    index += 1
                    let item = tokens[index]
                    let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let k = String(parts[0])
                    let v = parts.count > 1 ? String(parts[1]) : ""
                    if v.hasPrefix("@") {
                        formParts.append(MultipartField(key: k, value: String(v.dropFirst()), kind: .file))
                    } else {
                        formParts.append(MultipartField(key: k, value: v, kind: .text))
                    }
                }
            case "-u", "--user":
                if index + 1 < tokens.count {
                    index += 1
                    let creds = tokens[index].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    auth.type = .basic
                    auth.basicUsername = String(creds[0])
                    auth.basicPassword = creds.count > 1 ? String(creds[1]) : ""
                }
            case "--url":
                if index + 1 < tokens.count {
                    index += 1
                    rawURL = tokens[index]
                }
            case "-A", "--user-agent":
                if index + 1 < tokens.count {
                    index += 1
                    headers.append(KeyValuePair(key: "User-Agent", value: tokens[index], isEnabled: true))
                }
            case "-b", "--cookie":
                if index + 1 < tokens.count {
                    index += 1
                    headers.append(KeyValuePair(key: "Cookie", value: tokens[index], isEnabled: true))
                }
            case "-L", "--location", "-i", "--include", "-s", "--silent", "-v", "--verbose", "-k", "--insecure", "--compressed":
                break
            default:
                if token.hasPrefix("-X") && token.count > 2 {
                    let m = String(token.dropFirst(2)).uppercased()
                    if let parsedMethod = HTTPMethod(rawValue: m) {
                        method = parsedMethod
                    }
                } else if !token.hasPrefix("-"), rawURL == nil {
                    rawURL = token
                }
            }
            index += 1
        }

        guard let foundURL = rawURL, !foundURL.isEmpty else {
            throw CurlParseError.missingURL
        }

        let (baseURL, queryParams) = URLBuilder.splitBaseURLAndQueryParams(from: foundURL)

        var body = RequestBody()
        if !formParts.isEmpty {
            body.type = .multipart
            body.multipartFields = formParts
        } else if !urlEncodedParts.isEmpty {
            body.type = .urlEncoded
            body.formFields = urlEncodedParts
        } else if !dataParts.isEmpty {
            let joined = dataParts.joined(separator: "&")
            let contentType = headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?.value.lowercased() ?? ""
            if contentType.contains("application/x-www-form-urlencoded") {
                body.type = .urlEncoded
                body.formFields = joined.split(separator: "&").map { seg in
                    let parts = seg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    return KeyValuePair(
                        key: String(parts[0]).removingPercentEncoding ?? String(parts[0]),
                        value: parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? String(parts[1])) : ""
                    )
                }
            } else if contentType.contains("json") || JSONFormatter.validate(joined) == nil {
                body.type = .json
                body.rawText = JSONFormatter.prettyPrint(joined) ?? joined
            } else {
                body.type = .raw
                body.rawText = joined
            }
        }

        let resolvedMethod: HTTPMethod = {
            if forceGet { return .get }
            if let method { return method }
            if body.type != .none { return .post }
            return .get
        }()

        let parsedTitle: String = {
            if let url = URL(string: baseURL), let host = url.host {
                let path = url.path.isEmpty ? "/" : url.path
                return "\(host)\(path)"
            }
            return baseURL
        }()

        return APIRequest(
            name: parsedTitle,
            method: resolvedMethod,
            url: baseURL,
            queryParams: queryParams,
            headers: headers,
            body: body,
            auth: auth
        )
    }

    static func tokenizeShellCommand(_ command: String) -> [String] {
        // Normalize line continuations `\<newline>`
        let normalized = command
            .replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")

        var tokens: [String] = []
        var current = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var escapeNext = false
        var hasCurrentToken = false

        for ch in normalized {
            if escapeNext {
                current.append(ch)
                escapeNext = false
                hasCurrentToken = true
                continue
            }

            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                }
                hasCurrentToken = true
                continue
            }

            if inDoubleQuote {
                if ch == "\\" {
                    escapeNext = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                } else {
                    current.append(ch)
                }
                hasCurrentToken = true
                continue
            }

            if ch == "\\" {
                escapeNext = true
                hasCurrentToken = true
            } else if ch == "'" {
                inSingleQuote = true
                hasCurrentToken = true
            } else if ch == "\"" {
                inDoubleQuote = true
                hasCurrentToken = true
            } else if ch.isWhitespace {
                if hasCurrentToken {
                    tokens.append(current)
                    current = ""
                    hasCurrentToken = false
                }
            } else {
                current.append(ch)
                hasCurrentToken = true
            }
        }

        if hasCurrentToken {
            tokens.append(current)
        }

        return tokens
    }
}
