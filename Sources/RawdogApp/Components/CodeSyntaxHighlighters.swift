import AppKit

enum JSONSyntaxHighlighter {
    static func applyHighlight(to storage: NSMutableAttributedString, font: NSFont, isDark: Bool) {
        let json = storage.string
        let ns = json as NSString
        let totalLength = ns.length
        guard totalLength > 0 else { return }

        let keyColor = isDark
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.68, alpha: 1)
        let stringColor = isDark
            ? NSColor(calibratedRed: 0.62, green: 0.85, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.13, green: 0.52, blue: 0.22, alpha: 1)
        let numberColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.74, green: 0.38, blue: 0.05, alpha: 1)
        let keywordColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.62, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.58, green: 0.19, blue: 0.74, alpha: 1)
        let commentColor = isDark
            ? NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.54, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.48, alpha: 1)
        let punctuationColor = NSColor.secondaryLabelColor

        storage.setAttributes([
            .font: font,
            .foregroundColor: NSColor.labelColor
        ], range: NSRange(location: 0, length: totalLength))

        var i = 0

        while i < totalLength {
            let ch = ns.character(at: i)

            // Line comments (// ...) and block comments (/* ... */)
            if ch == 47, i + 1 < totalLength { // '/'
                let next = ns.character(at: i + 1)
                if next == 47 { // '//'
                    let start = i
                    i += 2
                    while i < totalLength {
                        let c = ns.character(at: i)
                        if c == 10 || c == 13 { break }
                        i += 1
                    }
                    storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: i - start))
                    continue
                } else if next == 42 { // '/*'
                    let start = i
                    i += 2
                    while i < totalLength {
                        if ns.character(at: i) == 42, i + 1 < totalLength, ns.character(at: i + 1) == 47 {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: i - start))
                    continue
                }
            }

            // String literal (either key or string value)
            if ch == 34 { // '"'
                let start = i
                i += 1
                var escaped = false
                while i < totalLength {
                    let c = ns.character(at: i)
                    if escaped {
                        escaped = false
                    } else if c == 92 { // '\'
                        escaped = true
                    } else if c == 34 { // '"'
                        i += 1
                        break
                    }
                    i += 1
                }
                let range = NSRange(location: start, length: i - start)

                // Peek ahead skipping whitespace for ':' to distinguish object key
                var lookahead = i
                var isKey = false
                while lookahead < totalLength {
                    let lc = ns.character(at: lookahead)
                    if lc == 32 || lc == 9 || lc == 10 || lc == 13 {
                        lookahead += 1
                    } else {
                        isKey = (lc == 58) // ':'
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: isKey ? keyColor : stringColor, range: range)
                continue
            }

            // Punctuation
            if ch == 123 || ch == 125 || ch == 91 || ch == 93 || ch == 58 || ch == 44 {
                storage.addAttribute(.foregroundColor, value: punctuationColor, range: NSRange(location: i, length: 1))
                i += 1
                continue
            }

            // Numbers
            if (ch >= 48 && ch <= 57) || ch == 45 { // 0-9 or '-'
                let start = i
                i += 1
                while i < totalLength {
                    let c = ns.character(at: i)
                    if (c >= 48 && c <= 57) || c == 46 || c == 101 || c == 69 || c == 43 || c == 45 {
                        i += 1
                    } else {
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: numberColor, range: NSRange(location: start, length: i - start))
                continue
            }

            // Booleans & null
            if ch == 116 && i + 4 <= totalLength && ns.substring(with: NSRange(location: i, length: 4)) == "true" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 4))
                i += 4
                continue
            }
            if ch == 102 && i + 5 <= totalLength && ns.substring(with: NSRange(location: i, length: 5)) == "false" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 5))
                i += 5
                continue
            }
            if ch == 110 && i + 4 <= totalLength && ns.substring(with: NSRange(location: i, length: 4)) == "null" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 4))
                i += 4
                continue
            }

            i += 1
        }
    }
}

/// Colors JavaScript for the script editor: comments, strings (including template literals),
/// numbers, keywords, and the `pm` / `console` globals.
enum JavaScriptSyntaxHighlighter {
    private static let keywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "delete",
        "do", "else", "export", "extends", "finally", "for", "function", "if", "import", "in",
        "instanceof", "let", "new", "of", "return", "switch", "this", "throw", "try", "typeof",
        "var", "void", "while", "yield", "true", "false", "null", "undefined", "NaN", "Infinity"
    ]
    private static let globals: Set<String> = [
        "pm", "console", "postman", "JSON", "Math", "Date", "Object", "Array", "String", "Number",
        "Promise", "responseBody", "responseCode", "tests"
    ]

    static func applyHighlight(to storage: NSMutableAttributedString, font: NSFont, isDark: Bool) {
        let ns = storage.string as NSString
        let length = ns.length
        guard length > 0 else { return }

        let stringColor = isDark
            ? NSColor(calibratedRed: 0.62, green: 0.85, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.13, green: 0.52, blue: 0.22, alpha: 1)
        let numberColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.74, green: 0.38, blue: 0.05, alpha: 1)
        let keywordColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.62, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.58, green: 0.19, blue: 0.74, alpha: 1)
        let globalColor = isDark
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.68, alpha: 1)
        let commentColor = isDark
            ? NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.54, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.48, alpha: 1)

        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: length))

        func color(_ start: Int, _ end: Int, _ color: NSColor) {
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
        }
        func isIdentifier(_ c: unichar) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 || c == 36
        }

        var i = 0
        var previousSignificant: unichar = 0
        while i < length {
            let ch = ns.character(at: i)
            let next: unichar = i + 1 < length ? ns.character(at: i + 1) : 0

            if ch == 47 && next == 47 { // //
                let start = i
                while i < length, ns.character(at: i) != 10 { i += 1 }
                color(start, i, commentColor)
                continue
            }
            if ch == 47 && next == 42 { // /*
                let start = i
                i += 2
                while i < length, !(ns.character(at: i) == 42 && i + 1 < length && ns.character(at: i + 1) == 47) { i += 1 }
                i = min(length, i + 2)
                color(start, i, commentColor)
                continue
            }
            if ch == 34 || ch == 39 || ch == 96 { // " ' `
                let start = i
                i += 1
                while i < length {
                    let c = ns.character(at: i)
                    if c == 92 { i += 2; continue }
                    i += 1
                    if c == ch || (ch != 96 && c == 10) { break }
                }
                i = min(i, length)
                color(start, i, stringColor)
                previousSignificant = ch
                continue
            }
            if ch >= 48 && ch <= 57 && !isIdentifier(previousSignificant) {
                let start = i
                while i < length, isIdentifier(ns.character(at: i)) || ns.character(at: i) == 46 { i += 1 }
                color(start, i, numberColor)
                previousSignificant = 48
                continue
            }
            if isIdentifier(ch) {
                let start = i
                while i < length, isIdentifier(ns.character(at: i)) { i += 1 }
                let word = ns.substring(with: NSRange(location: start, length: i - start))
                let afterDot = previousSignificant == 46
                if !afterDot && keywords.contains(word) {
                    color(start, i, keywordColor)
                } else if !afterDot && globals.contains(word) {
                    color(start, i, globalColor)
                }
                previousSignificant = 97
                continue
            }
            if ch != 32 && ch != 9 && ch != 10 && ch != 13 {
                previousSignificant = ch
            }
            i += 1
        }
    }
}
