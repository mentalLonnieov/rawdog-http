import Foundation

public enum JSONFormatter {
    public static func prettyPrint(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let formatted = try? JSONSerialization.data(
               withJSONObject: object,
               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
           ) {
            return String(data: formatted, encoding: .utf8)
        }
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        return prettyPrint(raw)
    }

    public static func prettyPrint(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, validate(trimmed) == nil else { return nil }
        return prettyPrintJSONC(text)
    }

    public static func minify(_ text: String) -> String? {
        let sanitized = sanitizeJSONC(text)
        guard let data = sanitized.data(using: .utf8) else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        guard let compact = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.withoutEscapingSlashes]
        ) else {
            return nil
        }
        return String(data: compact, encoding: .utf8)
    }

    public static func validate(_ text: String) -> String? {
        let sanitized = sanitizeJSONC(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.isEmpty { return nil }
        guard let data = sanitized.data(using: .utf8) else {
            return "Invalid UTF-8 encoding"
        }
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            return nil
        } catch let error as NSError {
            return error.localizedDescription
        }
    }

    /// Strips `//` line comments and `/* ... */` block comments outside of JSON string literals.
    public static func stripComments(from text: String) -> String {
        guard text.contains("//") || text.contains("/*") else { return text }

        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        output.reserveCapacity(scalars.count)

        var i = 0
        let count = scalars.count
        var inString = false
        var escaped = false

        while i < count {
            let s = scalars[i]

            if inString {
                output.append(s)
                if escaped {
                    escaped = false
                } else if s == "\\" {
                    escaped = true
                } else if s == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if s == "\"" {
                inString = true
                output.append(s)
                i += 1
                continue
            }

            if s == "/", i + 1 < count {
                let next = scalars[i + 1]
                if next == "/" {
                    // Skip until newline, preserving the newline itself
                    i += 2
                    while i < count, scalars[i] != "\n", scalars[i] != "\r" {
                        i += 1
                    }
                    continue
                } else if next == "*" {
                    // Skip block comment, preserving newlines to keep line structure
                    i += 2
                    while i < count {
                        if scalars[i] == "*", i + 1 < count, scalars[i + 1] == "/" {
                            i += 2
                            break
                        }
                        if scalars[i] == "\n" {
                            output.append("\n")
                        }
                        i += 1
                    }
                    continue
                }
            }

            output.append(s)
            i += 1
        }

        return String(output)
    }

    /// Strips `//` / `/* */` comments and trailing commas before `}` or `]` (common when commenting out the last JSON field).
    public static func sanitizeJSONC(_ text: String) -> String {
        let uncommented = stripComments(from: text)
        return stripTrailingCommas(from: uncommented)
    }

    private static func stripTrailingCommas(from text: String) -> String {
        guard text.contains(",") else { return text }

        let scalars = Array(text.unicodeScalars)
        var output = String.UnicodeScalarView()
        output.reserveCapacity(scalars.count)

        var i = 0
        let count = scalars.count
        var inString = false
        var escaped = false

        while i < count {
            let s = scalars[i]

            if inString {
                output.append(s)
                if escaped {
                    escaped = false
                } else if s == "\\" {
                    escaped = true
                } else if s == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if s == "\"" {
                inString = true
                output.append(s)
                i += 1
                continue
            }

            if s == "," {
                var lookahead = i + 1
                while lookahead < count {
                    let c = scalars[lookahead]
                    if c == " " || c == "\t" || c == "\n" || c == "\r" {
                        lookahead += 1
                    } else {
                        break
                    }
                }
                if lookahead < count, scalars[lookahead] == "}" || scalars[lookahead] == "]" {
                    // Omit trailing comma
                    i += 1
                    continue
                }
            }

            output.append(s)
            i += 1
        }

        return String(output)
    }

    /// Toggles `// ` comments on all lines touched by `selectedRange`.
    public static func toggleLineComments(in text: String, selectedRange: NSRange) -> (newText: String, newSelectedRange: NSRange) {
        let nsText = text as NSString
        let safeLoc = min(max(0, selectedRange.location), nsText.length)
        let safeLen = min(max(0, selectedRange.length), nsText.length - safeLoc)
        let clampedRange = NSRange(location: safeLoc, length: safeLen)

        var lineRange = nsText.lineRange(for: clampedRange)
        // If selection spans multiple lines and ends right at the start of a new line, don't include that trailing line
        if clampedRange.length > 0 && lineRange.length > 0 {
            let selEnd = clampedRange.location + clampedRange.length
            let lineBeforeEnd = nsText.lineRange(for: NSRange(location: selEnd, length: 0))
            if lineBeforeEnd.location == selEnd && lineBeforeEnd.location > lineRange.location {
                lineRange.length = selEnd - lineRange.location
            }
        }

        let block = nsText.substring(with: lineRange)
        var lines = block.components(separatedBy: "\n")
        let hadTrailingNewline = block.hasSuffix("\n")
        if hadTrailingNewline && lines.last == "" {
            lines.removeLast()
        }

        let nonEmptyIndices = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        let targetIndices = nonEmptyIndices.isEmpty ? Array(lines.indices) : nonEmptyIndices

        let allCommented = targetIndices.allSatisfy { idx in
            lines[idx].drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("//")
        }

        var updatedLines = lines
        var firstLineDelta = 0
        var totalDelta = 0

        if allCommented {
            for (pos, idx) in lines.enumerated() {
                guard targetIndices.contains(pos) else { continue }
                let line = idx
                let indentCount = line.prefix(while: { $0 == " " || $0 == "\t" }).count
                let indent = String(line.prefix(indentCount))
                let rest = line.dropFirst(indentCount)
                let removed: Int
                let newLine: String
                if rest.hasPrefix("// ") {
                    newLine = indent + String(rest.dropFirst(3))
                    removed = -3
                } else if rest.hasPrefix("//") {
                    newLine = indent + String(rest.dropFirst(2))
                    removed = -2
                } else {
                    newLine = line
                    removed = 0
                }
                updatedLines[pos] = newLine
                if pos == 0 { firstLineDelta = removed }
                totalDelta += removed
            }
        } else {
            let minIndent = targetIndices
                .map { lines[$0].prefix(while: { $0 == " " || $0 == "\t" }).count }
                .min() ?? 0

            for pos in lines.indices {
                guard targetIndices.contains(pos) else { continue }
                let line = lines[pos]
                let splitIdx = line.index(line.startIndex, offsetBy: min(minIndent, line.count))
                let newLine = String(line[..<splitIdx]) + "// " + String(line[splitIdx...])
                updatedLines[pos] = newLine
                if pos == 0 { firstLineDelta = 3 }
                totalDelta += 3
            }
        }

        var replacement = updatedLines.joined(separator: "\n")
        if hadTrailingNewline {
            replacement += "\n"
        }

        let newText = nsText.replacingCharacters(in: lineRange, with: replacement)
        let newLoc: Int
        let newLen: Int
        if clampedRange.length == 0 {
            newLoc = max(lineRange.location, clampedRange.location + firstLineDelta)
            newLen = 0
        } else {
            newLoc = lineRange.location
            newLen = max(0, (replacement as NSString).length - (hadTrailingNewline ? 1 : 0))
        }

        return (newText, NSRange(location: newLoc, length: newLen))
    }

    // MARK: - JSONC Comment-Preserving Pretty Printer

    private enum JSONCToken {
        case openBrace
        case closeBrace
        case openBracket
        case closeBracket
        case colon
        case comma
        case value(String)
        case lineComment(text: String, isInline: Bool)
        case blockComment(text: String, isInline: Bool)
    }

    /// Indentation used by Beautify (one level).
    public static let beautifyIndentUnit = "    "

    private static func prettyPrintJSONC(_ text: String) -> String {
        let tokens = tokenizeJSONC(text)
        guard !tokens.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count + 32)
        var indentLevel = 0
        var atLineStart = true

        func writeIndent() {
            if atLineStart {
                if indentLevel > 0 {
                    output += String(repeating: beautifyIndentUnit, count: indentLevel)
                }
                atLineStart = false
            }
        }

        func newline() {
            if !atLineStart {
                output += "\n"
                atLineStart = true
            }
        }

        for i in tokens.indices {
            let token = tokens[i]
            let prev = i > 0 ? tokens[i - 1] : nil
            let next = i + 1 < tokens.count ? tokens[i + 1] : nil

            switch token {
            case .openBrace:
                writeIndent()
                output += "{"
                if case .closeBrace = next {
                    continue
                }
                newline()
                indentLevel += 1

            case .closeBrace:
                if case .openBrace = prev {
                    output += "}"
                    continue
                }
                indentLevel = max(0, indentLevel - 1)
                newline()
                writeIndent()
                output += "}"

            case .openBracket:
                writeIndent()
                output += "["
                if case .closeBracket = next {
                    continue
                }
                newline()
                indentLevel += 1

            case .closeBracket:
                if case .openBracket = prev {
                    output += "]"
                    continue
                }
                indentLevel = max(0, indentLevel - 1)
                newline()
                writeIndent()
                output += "]"

            case .colon:
                output += ": "

            case .comma:
                output += ","
                switch next {
                case .lineComment(_, let isInline) where isInline,
                     .blockComment(_, let isInline) where isInline:
                    break
                default:
                    newline()
                }

            case .value(let str):
                writeIndent()
                output += str

            case .lineComment(let comment, let isInline):
                if isInline && !atLineStart {
                    output += " " + comment
                    newline()
                } else {
                    newline()
                    writeIndent()
                    output += comment
                    newline()
                }

            case .blockComment(let comment, let isInline):
                if isInline && !atLineStart {
                    output += " " + comment
                    switch next {
                    case .comma, .colon:
                        break
                    case .closeBrace, .closeBracket, nil:
                        newline()
                    default:
                        output += " "
                    }
                } else {
                    newline()
                    writeIndent()
                    output += comment
                    newline()
                }
            }
        }

        while output.hasSuffix("\n") {
            output.removeLast()
        }
        return output
    }

    private static func tokenizeJSONC(_ text: String) -> [JSONCToken] {
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var i = 0
        var tokens: [JSONCToken] = []
        var sawNewlineSinceLastToken = true

        while i < count {
            let s = scalars[i]

            if s == " " || s == "\t" {
                i += 1
                continue
            }
            if s == "\n" || s == "\r" {
                sawNewlineSinceLastToken = true
                i += 1
                continue
            }

            if s == "/" && i + 1 < count {
                if scalars[i + 1] == "/" {
                    let start = i
                    i += 2
                    while i < count, scalars[i] != "\n", scalars[i] != "\r" {
                        i += 1
                    }
                    let commentText = String(String.UnicodeScalarView(scalars[start..<i]))
                    tokens.append(.lineComment(text: commentText, isInline: !sawNewlineSinceLastToken && !tokens.isEmpty))
                    sawNewlineSinceLastToken = false
                    continue
                } else if scalars[i + 1] == "*" {
                    let start = i
                    i += 2
                    while i < count {
                        if scalars[i] == "*", i + 1 < count, scalars[i + 1] == "/" {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    let commentText = String(String.UnicodeScalarView(scalars[start..<i]))
                    tokens.append(.blockComment(text: commentText, isInline: !sawNewlineSinceLastToken && !tokens.isEmpty))
                    sawNewlineSinceLastToken = false
                    continue
                }
            }

            switch s {
            case "{":
                tokens.append(.openBrace)
                i += 1
            case "}":
                tokens.append(.closeBrace)
                i += 1
            case "[":
                tokens.append(.openBracket)
                i += 1
            case "]":
                tokens.append(.closeBracket)
                i += 1
            case ":":
                tokens.append(.colon)
                i += 1
            case ",":
                tokens.append(.comma)
                i += 1
            case "\"":
                let start = i
                i += 1
                var escaped = false
                while i < count {
                    let c = scalars[i]
                    if escaped {
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "\"" {
                        i += 1
                        break
                    }
                    i += 1
                }
                let str = String(String.UnicodeScalarView(scalars[start..<i]))
                tokens.append(.value(str))
            default:
                let start = i
                while i < count {
                    let c = scalars[i]
                    if c == " " || c == "\t" || c == "\n" || c == "\r" ||
                        c == "{" || c == "}" || c == "[" || c == "]" ||
                        c == ":" || c == "," || c == "\"" || c == "/" {
                        break
                    }
                    i += 1
                }
                let val = String(String.UnicodeScalarView(scalars[start..<i]))
                tokens.append(.value(val))
            }

            sawNewlineSinceLastToken = false
        }

        return tokens
    }
}
