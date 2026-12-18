import Foundation

/// Re-indents HTML and XML bodies for the response's Pretty view: one element per line with its
/// children indented, and an element holding only a line of text kept on one line
/// (`<title>Not Found</title>`). Tags, attributes, comments and text are kept as sent; the contents
/// of `<pre>` and `<textarea>` are left untouched, and those of `<script>` and `<style>` only shifted.
public enum MarkupFormatter {
    public static func prettyPrint(_ text: String, html: Bool) -> String? {
        guard text.drop(while: { $0.isWhitespace }).first == "<" else { return nil }
        let tokens = tokenize(Array(text.utf8), html: html)
        guard tokens.contains(where: \.isTag) else { return nil }
        return format(tokens, html: html)
    }

    // MARK: Tokens

    private enum Token {
        case open(name: String, text: String, selfClosing: Bool)
        case close(name: String, text: String)
        case text(String)
        /// Comment, doctype, processing instruction or CDATA section.
        case other(String)
        /// An element whose contents aren't markup: `<script>`, `<style>`, `<pre>`, `<textarea>`.
        case raw(name: String, open: String, content: String, close: String)

        var isTag: Bool {
            switch self {
            case .open, .close, .raw: return true
            case .text, .other: return false
            }
        }
    }

    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
        "source", "track", "wbr",
    ]
    private static let rawTextElements: Set<String> = ["script", "style", "pre", "textarea"]
    /// Contents shown exactly as sent: whitespace in them is part of what the page displays.
    private static let preformattedElements: Set<String> = ["pre", "textarea"]
    /// HTML lets these end tags be left out: opening the key closes any of the listed elements
    /// still open directly above it (`<li>a<li>b` is two siblings).
    private static let implicitlyClosed: [String: Set<String>] = [
        "li": ["li"],
        "p": ["p"],
        "dt": ["dt", "dd"], "dd": ["dt", "dd"],
        "option": ["option"], "optgroup": ["option", "optgroup"],
        "tr": ["tr", "td", "th"],
        "td": ["td", "th"], "th": ["td", "th"],
        "thead": ["thead", "tbody", "tfoot", "tr", "td", "th"],
        "tbody": ["thead", "tbody", "tfoot", "tr", "td", "th"],
        "tfoot": ["thead", "tbody", "tfoot", "tr", "td", "th"],
    ]

    private static func tokenize(_ s: [UInt8], html: Bool) -> [Token] {
        let n = s.count
        var tokens: [Token] = []
        var textStart = 0
        var i = 0

        func string(_ from: Int, _ to: Int) -> String {
            String(decoding: s[from..<min(to, n)], as: UTF8.self)
        }
        func hasPrefix(_ prefix: String, at index: Int, caseInsensitive: Bool = false) -> Bool {
            let bytes = prefix.utf8
            guard index + bytes.count <= n else { return false }
            for (k, b) in bytes.enumerated() {
                let c = s[index + k]
                if c == b { continue }
                if caseInsensitive, lowercase(c) == b { continue }
                return false
            }
            return true
        }
        /// Index just past the first `terminator` at or after `from`, or `n` if there is none.
        func end(of terminator: String, from: Int) -> Int {
            var k = from
            while k < n {
                if hasPrefix(terminator, at: k) { return k + terminator.utf8.count }
                k += 1
            }
            return n
        }
        func flushText(upTo index: Int) {
            if index > textStart { tokens.append(.text(string(textStart, index))) }
        }

        while i < n {
            guard s[i] == UInt8(ascii: "<"), i + 1 < n else { i += 1; continue }
            let next = s[i + 1]
            let tagEnd: Int
            let token: Token

            if hasPrefix("<!--", at: i) {
                tagEnd = end(of: "-->", from: i + 4)
                token = .other(string(i, tagEnd))
            } else if hasPrefix("<![CDATA[", at: i) {
                tagEnd = end(of: "]]>", from: i + 9)
                token = .other(string(i, tagEnd))
            } else if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                guard let close = tagClose(s, from: i + 2) else { i += 1; continue }
                tagEnd = close + 1
                token = .other(string(i, tagEnd))
            } else if next == UInt8(ascii: "/"), i + 2 < n, isNameStart(s[i + 2]) {
                guard let close = tagClose(s, from: i + 2) else { i += 1; continue }
                tagEnd = close + 1
                token = .close(name: name(s, from: i + 2, html: html), text: string(i, tagEnd))
            } else if isNameStart(next) {
                guard let close = tagClose(s, from: i + 1) else { i += 1; continue }
                let tagName = name(s, from: i + 1, html: html)
                let selfClosing = s[close - 1] == UInt8(ascii: "/")
                let openText = string(i, close + 1)
                if html, !selfClosing, rawTextElements.contains(tagName) {
                    // Everything up to the matching end tag is content, `<` and all.
                    let endTag = "</" + tagName
                    let endTagLength = endTag.utf8.count
                    var k = close + 1
                    while k < n {
                        if s[k] == UInt8(ascii: "<"), k + endTagLength < n,
                           hasPrefix(endTag, at: k, caseInsensitive: true) {
                            let next = s[k + endTagLength]
                            if next == UInt8(ascii: ">") || next == UInt8(ascii: "/") || isSpace(next) {
                                break
                            }
                        }
                        k += 1
                    }
                    let closeEnd = k < n ? (tagClose(s, from: k + 2).map { $0 + 1 } ?? n) : n
                    tagEnd = closeEnd
                    token = .raw(name: tagName, open: openText, content: string(close + 1, k), close: string(k, closeEnd))
                } else {
                    tagEnd = close + 1
                    token = .open(name: tagName, text: openText, selfClosing: selfClosing)
                }
            } else {
                // A bare `<` in text, as in `a < b`.
                i += 1
                continue
            }

            flushText(upTo: i)
            tokens.append(token)
            i = tagEnd
            textStart = tagEnd
        }
        flushText(upTo: n)
        return tokens
    }

    /// Index of the `>` that ends the tag starting before `from`, skipping `>` inside quoted
    /// attribute values; `nil` if the tag never ends.
    private static func tagClose(_ s: [UInt8], from: Int) -> Int? {
        var quote: UInt8?
        var lastNonSpace: UInt8 = 0
        var k = from
        while k < s.count {
            let c = s[k]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == UInt8(ascii: ">") {
                return k
            } else if (c == UInt8(ascii: "\"") || c == UInt8(ascii: "'")) && lastNonSpace == UInt8(ascii: "=") {
                quote = c
            }
            if !isSpace(c) { lastNonSpace = c }
            k += 1
        }
        return nil
    }

    private static func name(_ s: [UInt8], from: Int, html: Bool) -> String {
        var k = from
        while k < s.count, !isSpace(s[k]), s[k] != UInt8(ascii: "/"), s[k] != UInt8(ascii: ">") { k += 1 }
        let raw = String(decoding: s[from..<k], as: UTF8.self)
        return html ? raw.lowercased() : raw
    }

    private static func isNameStart(_ c: UInt8) -> Bool {
        (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z")) || (c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z"))
            || c == UInt8(ascii: "_") || c == UInt8(ascii: ":") || c >= 0x80
    }

    private static func isSpace(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C
    }

    private static func lowercase(_ c: UInt8) -> UInt8 {
        c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z") ? c + 32 : c
    }

    // MARK: Layout

    private static func format(_ tokens: [Token], html: Bool) -> String {
        let unit = JSONFormatter.beautifyIndentUnit
        var lines: [String] = []
        var open: [String] = []

        func emit(_ line: String, depth: Int) {
            lines.append(String(repeating: unit, count: depth) + line)
        }
        func closes(_ token: Token, _ name: String) -> String? {
            if case let .close(closeName, text) = token, closeName == name { return text }
            return nil
        }

        var k = 0
        while k < tokens.count {
            switch tokens[k] {
            case let .text(text):
                for line in text.split(whereSeparator: \.isNewline) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { emit(trimmed, depth: open.count) }
                }

            case let .other(text):
                emit(text, depth: open.count)

            case let .raw(name, openTag, content, closeTag):
                if preformattedElements.contains(name) {
                    emit(openTag + content + closeTag, depth: open.count)
                } else if content.allSatisfy(\.isWhitespace) {
                    emit(openTag + closeTag, depth: open.count)
                } else {
                    emit(openTag, depth: open.count)
                    for line in dedented(content) {
                        if line.isEmpty { lines.append("") } else { emit(line, depth: open.count + 1) }
                    }
                    if !closeTag.isEmpty { emit(closeTag, depth: open.count) }
                }

            case let .open(name, text, selfClosing):
                if selfClosing || (html && voidElements.contains(name)) {
                    emit(text, depth: open.count)
                    break
                }
                if html, let closed = implicitlyClosed[name] {
                    while let top = open.last, closed.contains(top) { open.removeLast() }
                }
                // `<b></b>` and `<b>one line of text</b>` stay on one line.
                if k + 1 < tokens.count, let closeText = closes(tokens[k + 1], name) {
                    emit(text + closeText, depth: open.count)
                    k += 2
                    continue
                }
                if k + 2 < tokens.count, case let .text(inner) = tokens[k + 1],
                   let closeText = closes(tokens[k + 2], name) {
                    let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.contains(where: \.isNewline) {
                        emit(text + trimmed + closeText, depth: open.count)
                        k += 3
                        continue
                    }
                }
                emit(text, depth: open.count)
                open.append(name)

            case let .close(name, text):
                // A stray end tag is shown where it is without closing anything.
                if let index = open.lastIndex(of: name) { open.removeSubrange(index...) }
                emit(text, depth: open.count)
            }
            k += 1
        }
        return lines.joined(separator: "\n")
    }

    /// Lines of a `<script>` or `<style>` body without the blank lines around it and without the
    /// indentation all its lines share.
    private static func dedented(_ content: String) -> [String] {
        let allLines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = allLines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }),
              let last = allLines.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }) else { return [] }
        let lines = allLines[first...last]
        let shared = lines.lazy.filter { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.prefix(while: { $0 == " " || $0 == "\t" }).count }
            .min() ?? 0
        return lines.map { line in
            line.allSatisfy(\.isWhitespace) ? "" : String(line.dropFirst(shared))
        }
    }
}
