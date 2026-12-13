import Foundation

/// Finds the bracket that pairs with the one next to the caret, so an editor can highlight both,
/// like Xcode does. Brackets inside strings and comments are skipped.
public enum BracketMatcher {
    /// How strings and comments are told apart from code.
    public enum Syntax: Sendable {
        /// No strings or comments: every bracket counts.
        case plain
        /// `"` strings, plus `//` and `/* */` comments (allowed in request bodies).
        case json
        /// `"`, `'` and `` ` `` strings, plus `//` and `/* */` comments.
        case javaScript
    }

    /// The UTF-16 offsets of a bracket pair.
    public struct Match: Equatable, Sendable {
        public let open: Int
        public let close: Int

        public init(open: Int, close: Int) {
            self.open = open
            self.close = close
        }
    }

    /// Texts longer than this (in UTF-16 units) are not searched, so moving the caret stays instant.
    public static let defaultLimit = 2_000_000

    /// The pair of the bracket just before `caret`, or else just after it; nil when neither side
    /// has a bracket in code, or it has no partner.
    public static func match(
        in text: NSString,
        caret: Int,
        syntax: Syntax,
        limit: Int = defaultLimit
    ) -> Match? {
        let length = text.length
        guard length > 0, length <= limit, caret >= 0, caret <= length else { return nil }

        let before = caret - 1
        let after = caret
        let hasBefore = before >= 0 && kind(of: text.character(at: before)) != nil
        let hasAfter = after < length && kind(of: text.character(at: after)) != nil
        guard hasBefore || hasAfter else { return nil }
        let lastCandidate = hasAfter ? after : before

        let buffer = UnsafeMutablePointer<unichar>.allocate(capacity: length)
        defer { buffer.deallocate() }
        text.getCharacters(buffer, range: NSRange(location: 0, length: length))

        // Brackets still open: their kind and offset.
        var stack: [(kind: UInt8, offset: Int)] = []
        // The opening bracket being matched and the stack size just below it.
        var target: Int?
        var targetDepth = 0

        var i = 0
        while i < length {
            let c = buffer[i]
            let next: unichar = i + 1 < length ? buffer[i + 1] : 0

            if syntax != .plain {
                if c == slash && next == slash {
                    i += 2
                    while i < length, buffer[i] != newline { i += 1 }
                    if target == nil && i > lastCandidate { return nil }
                    continue
                }
                if c == slash && next == star {
                    i += 2
                    while i < length, !(buffer[i] == star && i + 1 < length && buffer[i + 1] == slash) { i += 1 }
                    i = min(length, i + 2)
                    if target == nil && i > lastCandidate { return nil }
                    continue
                }
                if c == doubleQuote || (syntax == .javaScript && (c == singleQuote || c == backtick)) {
                    i += 1
                    while i < length {
                        let s = buffer[i]
                        if s == backslash { i += 2; continue }
                        i += 1
                        if s == c || (c != backtick && s == newline) { break }
                    }
                    i = min(i, length)
                    if target == nil && i > lastCandidate { return nil }
                    continue
                }
            }

            if let bracket = kind(of: c) {
                let isCandidate = target == nil && ((hasBefore && i == before) || (hasAfter && i == after))
                if bracket.isOpen {
                    if isCandidate {
                        target = i
                        targetDepth = stack.count
                    }
                    stack.append((bracket.kind, i))
                } else if let top = stack.last, top.kind == bracket.kind {
                    if isCandidate { return Match(open: top.offset, close: i) }
                    stack.removeLast()
                    if let open = target, stack.count == targetDepth { return Match(open: open, close: i) }
                } else if isCandidate {
                    return nil // A closing bracket with nothing to close.
                }
            }
            i += 1
            if target == nil && i > lastCandidate { return nil }
        }
        return nil
    }

    private static let slash: unichar = 0x2F
    private static let star: unichar = 0x2A
    private static let backslash: unichar = 0x5C
    private static let newline: unichar = 0x0A
    private static let doubleQuote: unichar = 0x22
    private static let singleQuote: unichar = 0x27
    private static let backtick: unichar = 0x60

    /// 0 for `()`, 1 for `[]`, 2 for `{}`.
    private static func kind(of c: unichar) -> (kind: UInt8, isOpen: Bool)? {
        switch c {
        case 0x28: return (0, true)   // (
        case 0x29: return (0, false)  // )
        case 0x5B: return (1, true)   // [
        case 0x5D: return (1, false)  // ]
        case 0x7B: return (2, true)   // {
        case 0x7D: return (2, false)  // }
        default: return nil
        }
    }
}
