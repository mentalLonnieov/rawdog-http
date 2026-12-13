import AppKit

/// Colors HTML and XML: tag names, attribute names and values, comments, doctypes and processing
/// instructions, and character references like `&amp;`. The contents of `<script>` and `<style>`
/// are left plain, so a `<` in them isn't taken for a tag.
enum MarkupSyntaxHighlighter {
    static func applyHighlight(to storage: NSMutableAttributedString, font: NSFont, isDark: Bool) {
        let ns = storage.string as NSString
        let length = ns.length

        let tagColor = isDark
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.68, alpha: 1)
        let attributeColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.62, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.58, green: 0.19, blue: 0.74, alpha: 1)
        let valueColor = isDark
            ? NSColor(calibratedRed: 0.62, green: 0.85, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.13, green: 0.52, blue: 0.22, alpha: 1)
        let entityColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.74, green: 0.38, blue: 0.05, alpha: 1)
        let commentColor = isDark
            ? NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.54, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.48, alpha: 1)
        let punctuationColor = NSColor.secondaryLabelColor

        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: length))
        guard length > 0 else { return }

        func color(_ start: Int, _ end: Int, _ color: NSColor) {
            guard end > start else { return }
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
        }
        func char(_ i: Int) -> unichar { i < length ? ns.character(at: i) : 0 }
        func hasPrefix(_ prefix: String, at i: Int) -> Bool {
            let p = prefix as NSString
            guard i + p.length <= length else { return false }
            return ns.compare(prefix, options: .caseInsensitive, range: NSRange(location: i, length: p.length)) == .orderedSame
        }
        /// Index just past `terminator` at or after `from`, or the end of the text.
        func end(of terminator: String, from: Int) -> Int {
            let found = ns.range(of: terminator, options: [], range: NSRange(location: from, length: length - from))
            return found.location == NSNotFound ? length : found.location + found.length
        }
        func isSpace(_ c: unichar) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }
        func isNameStart(_ c: unichar) -> Bool {
            (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || c == 0x5F || c == 0x3A || c >= 0x80
        }

        let lt: unichar = 0x3C, gt: unichar = 0x3E, slash: unichar = 0x2F, equals: unichar = 0x3D
        var i = 0
        while i < length {
            let c = char(i)

            if c == 0x26 { // & — a character reference such as &amp; or &#160;
                var k = i + 1
                while k < length, k - i <= 32, isNameStart(char(k)) || (char(k) >= 0x30 && char(k) <= 0x39) || char(k) == 0x23 { k += 1 }
                if char(k) == 0x3B, k > i + 1 { color(i, k + 1, entityColor); i = k + 1 } else { i += 1 }
                continue
            }
            guard c == lt else { i += 1; continue }
            let next = char(i + 1)

            if hasPrefix("<!--", at: i) {
                let stop = end(of: "-->", from: i + 4)
                color(i, stop, commentColor)
                i = stop
            } else if hasPrefix("<![CDATA[", at: i) {
                let stop = end(of: "]]>", from: i + 9)
                color(i, i + 9, commentColor)
                if stop - 3 >= i + 9, hasPrefix("]]>", at: stop - 3) { color(stop - 3, stop, commentColor) }
                i = stop
            } else if next == 0x21 || next == 0x3F { // <!DOCTYPE …> and <?xml …?>
                let stop = end(of: ">", from: i + 2)
                color(i, stop, commentColor)
                i = stop
            } else if isNameStart(next) || (next == slash && isNameStart(char(i + 2))) {
                let isClosing = next == slash
                var k = i + (isClosing ? 2 : 1)
                color(i, k, punctuationColor)
                let nameStart = k
                while k < length, !isSpace(char(k)), char(k) != slash, char(k) != gt { k += 1 }
                color(nameStart, k, tagColor)
                let name = ns.substring(with: NSRange(location: nameStart, length: k - nameStart)).lowercased()

                var selfClosing = false
                while k < length {
                    let a = char(k)
                    if isSpace(a) { k += 1; continue }
                    if a == gt { color(k, k + 1, punctuationColor); k += 1; break }
                    if a == slash { color(k, k + 1, punctuationColor); selfClosing = true; k += 1; continue }
                    if a == lt { break } // an unterminated tag; let the next one start fresh
                    selfClosing = false
                    let attributeStart = k
                    while k < length, !isSpace(char(k)), char(k) != equals, char(k) != gt, char(k) != slash, char(k) != lt { k += 1 }
                    color(attributeStart, k, attributeColor)
                    var v = k
                    while v < length, isSpace(char(v)) { v += 1 }
                    guard char(v) == equals else { continue }
                    color(v, v + 1, punctuationColor)
                    v += 1
                    while v < length, isSpace(char(v)) { v += 1 }
                    let valueStart = v
                    let quote = char(v)
                    if quote == 0x22 || quote == 0x27 {
                        v += 1
                        while v < length, char(v) != quote { v += 1 }
                        v = min(v + 1, length)
                    } else {
                        while v < length, !isSpace(char(v)), char(v) != gt { v += 1 }
                    }
                    color(valueStart, v, valueColor)
                    k = v
                }
                i = k

                // Script and style bodies aren't markup: skip to their end tag.
                if !isClosing, !selfClosing, name == "script" || name == "style" {
                    let found = ns.range(of: "</" + name, options: .caseInsensitive, range: NSRange(location: i, length: length - i))
                    i = found.location == NSNotFound ? length : found.location
                }
            } else {
                i += 1
            }
        }
    }
}
