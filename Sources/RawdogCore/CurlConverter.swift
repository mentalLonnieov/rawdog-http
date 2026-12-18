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
                    lines.append("  --form-string '\(shellEscape("\(k)=\(v)"))'")
                }
            }
        }

        return lines.joined(separator: " \\\n")
    }

    private static func shellEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }

    // MARK: - Import / Parse

    /// True when `text` is a cURL command (optionally after a `$ ` / `% ` shell prompt), as pasted
    /// from a browser's "Copy as cURL", API docs or a terminal.
    public static func looksLikeCurlCommand(_ text: String) -> Bool {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if trimmed.hasPrefix("$ ") || trimmed.hasPrefix("% ") {
            trimmed = trimmed.dropFirst(2).drop(while: \.isWhitespace)
        }
        guard trimmed.count > 5, trimmed.prefix(4).lowercased() == "curl" else { return false }
        // `curl https://…`, or `curl\` continued on the next line.
        guard let next = trimmed.dropFirst(4).first else { return false }
        return next.isWhitespace || next == "\\"
    }

    /// Replaces what a cURL command describes (method, URL, params, headers, body, auth) in
    /// `existing`, keeping its identity, name, scripts and settings — what pasting a cURL command
    /// into the URL bar does.
    public static func apply(_ parsed: APIRequest, onto existing: APIRequest) -> APIRequest {
        var result = existing
        result.kind = parsed.kind
        result.method = parsed.method
        result.url = parsed.url
        result.queryParams = parsed.queryParams
        result.headers = parsed.headers
        result.body = parsed.body
        result.auth = parsed.auth
        if existing.name == APIRequest().name {
            result.name = parsed.name
        }
        return result
    }

    /// Options whose argument is consumed but has no counterpart in a request.
    private static let ignoredOptionsWithArgument: Set<String> = [
        "-o", "--output", "-m", "--max-time", "--connect-timeout", "-w", "--write-out",
        "--retry", "--retry-delay", "--retry-max-time", "-x", "--proxy", "-U", "--proxy-user",
        "-c", "--cookie-jar", "-E", "--cert", "--key", "--cacert", "--capath", "--cert-type",
        "--key-type", "--pass", "--resolve", "--connect-to", "--limit-rate", "-y", "--speed-time",
        "-Y", "--speed-limit", "--max-redirs", "--interface", "-K", "--config", "--unix-socket",
        "-D", "--dump-header", "--trace", "--trace-ascii", "--stderr", "-r", "--range",
        "--max-filesize", "--dns-servers", "--local-port", "-z", "--time-cond", "--expect100-timeout",
        "--happy-eyeballs-timeout-ms", "--keepalive-time", "--tls-max", "--ciphers", "--noproxy"
    ]

    /// Short options that take an argument, which may also be attached (`-XPOST`, `-HAccept: x`).
    private static let shortOptionsWithArgument: Set<Character> = [
        "X", "H", "d", "F", "u", "A", "b", "e", "o", "m", "w", "x", "U", "c", "E", "K", "D", "r", "y", "Y", "z"
    ]

    public static func parse(_ input: String) throws -> APIRequest {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$ ") || trimmed.hasPrefix("% ") {
            trimmed = String(trimmed.dropFirst(2))
        }
        guard !trimmed.isEmpty else { throw CurlParseError.emptyInput }

        var tokens = tokenizeShellCommand(trimmed)
        guard !tokens.isEmpty else { throw CurlParseError.emptyInput }
        if tokens[0].lowercased() == "curl" {
            tokens.removeFirst()
        }

        var method: HTTPMethod?
        var rawURL: String?
        var headers: [KeyValuePair] = []
        var auth = AuthConfig()
        var dataParts: [String] = []
        var urlEncodedParts: [KeyValuePair] = []
        var formParts: [MultipartField] = []
        var isJSONOption = false
        var forceGet = false
        var headOnly = false
        var extraQueryParams: [KeyValuePair] = []

        func addHeader(_ key: String, _ value: String) {
            headers.append(KeyValuePair(key: key, value: value, isEnabled: true))
        }

        func hasHeader(_ name: String) -> Bool {
            headers.contains { $0.key.caseInsensitiveCompare(name) == .orderedSame }
        }

        var index = 0
        var endOfOptions = false
        while index < tokens.count {
            var option = tokens[index]
            var attachedValue: String?
            index += 1

            if endOfOptions || !option.hasPrefix("-") || option == "-" {
                if rawURL == nil { rawURL = option }
                continue
            }
            if option == "--" {
                endOfOptions = true
                continue
            }
            // `-XPOST`, `-H'Accept: x'`: a short option with its value attached.
            if !option.hasPrefix("--"), option.count > 2 {
                let letter = option[option.index(after: option.startIndex)]
                if shortOptionsWithArgument.contains(letter) {
                    attachedValue = String(option.dropFirst(2))
                    option = "-\(letter)"
                } else if option.dropFirst().contains(where: { shortOptionsWithArgument.contains($0) }) {
                    // Combined flags ending in an option that takes an argument, e.g. `-sSX POST`.
                    let letters = option.dropFirst()
                    if let last = letters.last, shortOptionsWithArgument.contains(last),
                       letters.dropLast().allSatisfy({ !shortOptionsWithArgument.contains($0) }) {
                        if letters.contains("G") { forceGet = true }
                        if letters.contains("I") { headOnly = true }
                        option = "-\(last)"
                    }
                } else {
                    // Combined boolean flags such as `-sSL` or `-sG`.
                    if option.contains("G") { forceGet = true }
                    if option.contains("I") { headOnly = true }
                    continue
                }
            }

            func value() -> String? {
                if let attachedValue { return attachedValue }
                guard index < tokens.count else { return nil }
                defer { index += 1 }
                return tokens[index]
            }

            switch option {
            case "-X", "--request":
                if let v = value(), let parsed = HTTPMethod(rawValue: v.uppercased()) {
                    method = parsed
                }
            case "-G", "--get":
                forceGet = true
            case "-I", "--head":
                headOnly = true
            case "-H", "--header":
                guard let header = value() else { break }
                if let colon = header.firstIndex(of: ":") {
                    let k = String(header[..<colon]).trimmingCharacters(in: .whitespaces)
                    let v = String(header[header.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    guard !k.isEmpty else { break }
                    if k.caseInsensitiveCompare("Authorization") == .orderedSame,
                       v.lowercased().hasPrefix("bearer ") {
                        auth.type = .bearer
                        auth.bearerToken = String(v.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                    } else {
                        addHeader(k, v)
                    }
                } else if header.hasSuffix(";") {
                    // `-H 'X-Empty;'` sends the header with an empty value.
                    let k = String(header.dropLast()).trimmingCharacters(in: .whitespaces)
                    if !k.isEmpty { addHeader(k, "") }
                }
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii":
                if let v = value() { dataParts.append(v) }
            case "--json":
                if let v = value() {
                    dataParts.append(v)
                    isJSONOption = true
                }
            case "--data-urlencode":
                guard let item = value() else { break }
                if let eq = item.firstIndex(of: "=") {
                    urlEncodedParts.append(KeyValuePair(
                        key: String(item[..<eq]),
                        value: String(item[item.index(after: eq)...]),
                        isEnabled: true
                    ))
                } else {
                    urlEncodedParts.append(KeyValuePair(key: item, value: "", isEnabled: true))
                }
            case "-F", "--form", "--form-string":
                guard let item = value() else { break }
                let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let name = parts.first, !name.isEmpty else { break }
                let k = String(name)
                var v = parts.count > 1 ? String(parts[1]) : ""
                if option != "--form-string", v.hasPrefix("@") {
                    v.removeFirst()
                    // `@path;type=image/png` — drop curl's per-part attributes.
                    if let semicolon = v.firstIndex(of: ";") { v = String(v[..<semicolon]) }
                    formParts.append(MultipartField(key: k, value: v, kind: .file))
                } else {
                    formParts.append(MultipartField(key: k, value: v, kind: .text))
                }
            case "-u", "--user":
                guard let user = value() else { break }
                let creds = user.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                auth.type = .basic
                auth.basicUsername = creds.first.map(String.init) ?? ""
                auth.basicPassword = creds.count > 1 ? String(creds[1]) : ""
            case "--oauth2-bearer":
                if let v = value() {
                    auth.type = .bearer
                    auth.bearerToken = v
                }
            case "--url-query":
                if let v = value() { extraQueryParams.append(contentsOf: decodeFormPairs(v)) }
            case "--url":
                if let v = value(), rawURL == nil { rawURL = v }
            case "-A", "--user-agent":
                if let v = value() { addHeader("User-Agent", v) }
            case "-e", "--referer":
                if let v = value() { addHeader("Referer", v) }
            case "-b", "--cookie":
                if let v = value() { addHeader("Cookie", v) }
            default:
                if ignoredOptionsWithArgument.contains(option) {
                    _ = value()
                }
                // Other options are flags (`-L`, `--compressed`, `-k`…) with nothing to import.
            }
        }

        guard let foundURL = rawURL?.trimmingCharacters(in: .whitespaces), !foundURL.isEmpty else {
            throw CurlParseError.missingURL
        }

        let split = URLBuilder.splitBaseURLAndQueryParams(from: foundURL)
        let baseURL = split.baseURL
        var queryParams = split.params + extraQueryParams

        let contentType = headers.first { $0.key.caseInsensitiveCompare("Content-Type") == .orderedSame }?
            .value.lowercased() ?? ""

        var body = RequestBody()
        if forceGet {
            // `-G` sends the data as the query string instead of a body.
            for part in dataParts {
                queryParams.append(contentsOf: decodeFormPairs(part))
            }
            queryParams.append(contentsOf: urlEncodedParts)
        } else if !formParts.isEmpty {
            body.type = .multipart
            body.multipartFields = formParts
        } else if !urlEncodedParts.isEmpty && dataParts.isEmpty {
            body.type = .urlEncoded
            body.formFields = urlEncodedParts
        } else if !dataParts.isEmpty || !urlEncodedParts.isEmpty {
            let joined = dataParts.joined(separator: "&")
            if isJSONOption {
                if !hasHeader("Content-Type") { addHeader("Content-Type", "application/json") }
                if !hasHeader("Accept") { addHeader("Accept", "application/json") }
            }
            if !isJSONOption,
               contentType.contains("application/x-www-form-urlencoded")
                || (contentType.isEmpty && looksLikeFormData(joined)) {
                body.type = .urlEncoded
                body.formFields = dataParts.flatMap(decodeFormPairs) + urlEncodedParts
            } else if isJSONOption || contentType.contains("json") || JSONFormatter.validate(joined) == nil {
                body.type = .json
                body.rawText = JSONFormatter.prettyPrint(joined) ?? joined
            } else {
                body.type = .raw
                body.rawText = joined
            }
        }

        let resolvedMethod: HTTPMethod = {
            if let method { return method }
            if headOnly { return .head }
            if forceGet { return .get }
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

    /// `a=1&b=2` with no spaces or line breaks — what `curl -d` sends as a form by default.
    private static func looksLikeFormData(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return false }
        if text.hasPrefix("{") || text.hasPrefix("[") || text.hasPrefix("<") { return false }
        return text.split(separator: "&").allSatisfy { segment in
            guard let eq = segment.firstIndex(of: "=") else { return false }
            return eq != segment.startIndex
        }
    }

    private static func decodeFormPairs(_ text: String) -> [KeyValuePair] {
        text.split(separator: "&").map { segment in
            let parts = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            func decode(_ s: Substring) -> String {
                let plusDecoded = s.replacingOccurrences(of: "+", with: " ")
                return plusDecoded.removingPercentEncoding ?? plusDecoded
            }
            return KeyValuePair(
                key: decode(parts[0]),
                value: parts.count > 1 ? decode(parts[1]) : "",
                isEnabled: true
            )
        }
    }

    static func tokenizeShellCommand(_ command: String) -> [String] {
        // Line continuations: `\` (POSIX shells), `^` (Windows cmd) and `` ` `` (PowerShell).
        let normalized = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "^\n", with: " ")
            .replacingOccurrences(of: "`\n", with: " ")

        var tokens: [String] = []
        var current = ""
        var hasCurrentToken = false
        let chars = Array(normalized)
        var i = 0

        func finishToken() {
            if hasCurrentToken {
                tokens.append(current)
                current = ""
                hasCurrentToken = false
            }
        }

        while i < chars.count {
            let ch = chars[i]
            switch ch {
            case "\\":
                if i + 1 < chars.count {
                    current.append(chars[i + 1])
                    i += 1
                }
                hasCurrentToken = true
            case "'":
                hasCurrentToken = true
                i += 1
                while i < chars.count, chars[i] != "'" {
                    current.append(chars[i])
                    i += 1
                }
            case "$" where i + 1 < chars.count && chars[i + 1] == "'":
                // ANSI-C quoting, used by Chrome's "Copy as cURL" for bodies with special characters.
                hasCurrentToken = true
                i += 2
                while i < chars.count, chars[i] != "'" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 1
                        current.append(contentsOf: ansiCEscape(chars, &i))
                    } else {
                        current.append(chars[i])
                    }
                    i += 1
                }
            case "\"":
                hasCurrentToken = true
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count, "\"\\$`\n".contains(chars[i + 1]) {
                        i += 1
                    }
                    current.append(chars[i])
                    i += 1
                }
            default:
                if ch.isWhitespace {
                    finishToken()
                } else {
                    current.append(ch)
                    hasCurrentToken = true
                }
            }
            i += 1
        }
        finishToken()
        return tokens
    }

    /// Decodes the escape whose letter is at `chars[i]` inside `$'…'`, leaving `i` on its last character.
    private static func ansiCEscape(_ chars: [Character], _ i: inout Int) -> String {
        func hexValue(maxDigits: Int) -> UInt32? {
            var digits = ""
            while digits.count < maxDigits, i + 1 < chars.count, chars[i + 1].isHexDigit {
                digits.append(chars[i + 1])
                i += 1
            }
            return digits.isEmpty ? nil : UInt32(digits, radix: 16)
        }
        switch chars[i] {
        case "n": return "\n"
        case "t": return "\t"
        case "r": return "\r"
        case "a": return "\u{07}"
        case "b": return "\u{08}"
        case "e", "E": return "\u{1B}"
        case "f": return "\u{0C}"
        case "v": return "\u{0B}"
        case "x":
            if let v = hexValue(maxDigits: 2), let scalar = Unicode.Scalar(v) { return String(Character(scalar)) }
            return "\\x"
        case "u":
            if let v = hexValue(maxDigits: 4), let scalar = Unicode.Scalar(v) { return String(Character(scalar)) }
            return "\\u"
        case "U":
            if let v = hexValue(maxDigits: 8), let scalar = Unicode.Scalar(v) { return String(Character(scalar)) }
            return "\\U"
        default:
            // `\\`, `\'`, `\"`, `\?` and anything unknown stand for the character itself.
            return String(chars[i])
        }
    }
}
