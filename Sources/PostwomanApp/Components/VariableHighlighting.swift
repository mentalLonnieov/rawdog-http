import SwiftUI
import AppKit
import PostwomanCore

/// Variables of the active environment, as seen by editors that highlight `{{name}}` tokens.
struct VariableContext: Equatable, Sendable {
    var values: [String: String] = [:]
    var secretNames: Set<String> = []

    init() {}

    init(environment: APIEnvironment?) {
        guard let environment else { return }
        values = environment.dictionary()
        secretNames = Set(
            environment.variables
                .filter { $0.isEnabled && $0.isSecret }
                .map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
    }
}

private struct VariableContextKey: EnvironmentKey {
    static let defaultValue = VariableContext()
}

extension EnvironmentValues {
    var variableContext: VariableContext {
        get { self[VariableContextKey.self] }
        set { self[VariableContextKey.self] = newValue }
    }
}

/// Colors `{{name}}` tokens in a text storage:
/// - defined in the active environment → green token on a soft green pill + tooltip with the value;
/// - not defined → red token with a dotted underline + tooltip explaining why.
/// Only foreground/background/underline/tooltip are touched, so it layers on top of JSON highlighting.
enum VariableHighlighter {
    static func apply(to storage: NSMutableAttributedString, context: VariableContext, isDark: Bool) {
        let text = storage.string
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        storage.beginEditing()
        defer { storage.endEditing() }

        storage.removeAttribute(.backgroundColor, range: fullRange)
        storage.removeAttribute(.underlineStyle, range: fullRange)
        storage.removeAttribute(.underlineColor, range: fullRange)
        storage.removeAttribute(.toolTip, range: fullRange)

        let tokens = VariableResolver.tokens(in: text)
        guard !tokens.isEmpty else { return }

        let resolved = isDark
            ? NSColor(calibratedRed: 0.42, green: 0.86, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.08, green: 0.53, blue: 0.25, alpha: 1)
        let unresolved = NSColor.systemRed

        for token in tokens {
            if let value = context.values[token.name] {
                let shown = context.secretNames.contains(token.name) ? "••••••" : (value.isEmpty ? "(empty)" : value)
                storage.addAttributes([
                    .foregroundColor: resolved,
                    .backgroundColor: resolved.withAlphaComponent(isDark ? 0.16 : 0.12),
                    .toolTip: "\(token.name) = \(shown)"
                ], range: token.range)
            } else {
                storage.addAttributes([
                    .foregroundColor: unresolved,
                    .backgroundColor: unresolved.withAlphaComponent(isDark ? 0.14 : 0.08),
                    .underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: unresolved,
                    .toolTip: "Variable “\(token.name)” is not defined in the active environment"
                ], range: token.range)
            }
        }
    }
}
