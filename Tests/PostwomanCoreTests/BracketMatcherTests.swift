import Foundation
import Testing
@testable import PostwomanCore

@Suite("Matching brackets")
struct BracketMatcherTests {
    /// The pair around the caret, marked with `|` in `marked`.
    private func pair(_ marked: String, _ syntax: BracketMatcher.Syntax = .json) -> (Character, Character)? {
        let caret = (marked as NSString).range(of: "|").location
        let text = (marked as NSString).replacingOccurrences(of: "|", with: "") as NSString
        guard let match = BracketMatcher.match(in: text, caret: caret, syntax: syntax) else { return nil }
        let open = Character(text.substring(with: NSRange(location: match.open, length: 1)))
        let close = Character(text.substring(with: NSRange(location: match.close, length: 1)))
        return (open, close)
    }

    private func offsets(_ marked: String, _ syntax: BracketMatcher.Syntax = .json) -> [Int]? {
        let caret = (marked as NSString).range(of: "|").location
        let text = (marked as NSString).replacingOccurrences(of: "|", with: "") as NSString
        return BracketMatcher.match(in: text, caret: caret, syntax: syntax).map { [$0.open, $0.close] }
    }

    @Test func caretAfterOpeningBrace() {
        #expect(offsets(#"{|"a": {"b": 1}}"#) == [0, 14])
    }

    @Test func caretAfterClosingBrace() {
        #expect(offsets(#"{"a": {"b": 1}|}"#) == [6, 13])
        #expect(offsets(#"{"a": {"b": 1}}|"#) == [0, 14])
    }

    @Test func caretBeforeBracketWhenNoneBehind() {
        #expect(offsets(#"{"a": |[1, 2]}"#) == [6, 11])
    }

    @Test func bracketBehindTheCaretWins() {
        #expect(offsets("([|])", .plain) == [1, 2])
        #expect(offsets("(]|)", .plain) == nil)
    }

    @Test func everyKind() {
        #expect(pair("f(a, [1], {b: 2}|)", .javaScript).map { "\($0.0)\($0.1)" } == "{}")
        #expect(pair("f(|a)", .javaScript).map { "\($0.0)\($0.1)" } == "()")
        #expect(pair("x[|0]", .javaScript).map { "\($0.0)\($0.1)" } == "[]")
    }

    @Test func bracketsInStringsAreSkipped() {
        #expect(offsets(#"{|"a": "}{", "b": "{{token}}"}"#) == [0, 28])
        #expect(offsets(#"{"a": "{|"}"#) == nil)
    }

    @Test func bracketsInCommentsAreSkipped() {
        let js = """
        pm.test("x", () => {|
            // }
            /* } */
            const s = '}' + `}`;
        });
        """
        let match = offsets(js, .javaScript)
        let text = js.replacingOccurrences(of: "|", with: "") as NSString
        #expect(match == [19, text.length - 3])
    }

    @Test func singleQuotesAreTextInJSON() {
        #expect(offsets("{|'}'}", .json) == [0, 2])
        #expect(offsets("{|'}'}", .javaScript) == [0, 4])
    }

    @Test func plainCountsEveryBracket() {
        #expect(offsets(#"{|"}"}"#, .plain) == [0, 2])
    }

    @Test func unmatchedGivesNothing() {
        #expect(offsets(#"{|"a": 1"#) == nil)
        #expect(offsets(#""a": 1}|"#) == nil)
        #expect(offsets("{(|}", .plain) == nil)
        #expect(offsets("abc|", .plain) == nil)
        #expect(offsets("|", .plain) == nil)
    }

    @Test func strayClosersInsideAreIgnored() {
        #expect(offsets("{|a]b}", .plain) == [0, 4])
    }

    @Test func longTextsAreSkipped() {
        let text = "{" + String(repeating: " ", count: 100) + "}" as NSString
        #expect(BracketMatcher.match(in: text, caret: 1, syntax: .json, limit: 50) == nil)
        #expect(BracketMatcher.match(in: text, caret: 1, syntax: .json) == BracketMatcher.Match(open: 0, close: 101))
    }

    @Test func caretFarInLargeDocument() {
        let items = (0..<20_000).map { #"{"id": \#($0), "tags": ["a", "b"]}"# }.joined(separator: ",\n    ")
        let json = "[\n    " + items + "\n]" as NSString
        let clock = ContinuousClock()
        let start = clock.now
        let match = BracketMatcher.match(in: json, caret: 1, syntax: .json)
        let elapsed = clock.now - start
        #expect(match == BracketMatcher.Match(open: 0, close: json.length - 1))
        #expect(elapsed < .milliseconds(500))
    }
}
