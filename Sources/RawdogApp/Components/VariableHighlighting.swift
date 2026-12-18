import SwiftUI
import AppKit
import RawdogCore

/// Variables of the active environment, as seen by editors that highlight `{{name}}` tokens.
struct VariableContext: Equatable, Sendable {
    var values: [String: String] = [:]
    var secretNames: Set<String> = []
    /// Name of the active environment; `nil` when none is selected.
    var environmentName: String?

    init() {}

    init(environment: APIEnvironment?) {
        guard let environment else { return }
        environmentName = environment.name
        values = environment.dictionary()
        secretNames = Set(
            environment.variables
                .filter { $0.isEnabled && $0.isSecret }
                .map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
    }
}

/// Actions the variable hover card can perform on the active environment.
struct VariableActions: Sendable {
    /// Sets (or adds, when missing) a variable in the active environment.
    var setValue: @MainActor @Sendable (_ name: String, _ value: String) -> Void
    var openEnvironments: @MainActor @Sendable () -> Void
}

private struct VariableContextKey: EnvironmentKey {
    static let defaultValue = VariableContext()
}

private struct VariableActionsKey: EnvironmentKey {
    static let defaultValue: VariableActions? = nil
}

extension EnvironmentValues {
    var variableContext: VariableContext {
        get { self[VariableContextKey.self] }
        set { self[VariableContextKey.self] = newValue }
    }

    var variableActions: VariableActions? {
        get { self[VariableActionsKey.self] }
        set { self[VariableActionsKey.self] = newValue }
    }
}

extension NSAttributedString.Key {
    /// Marks a `{{name}}` token; the value is the variable name (`String`).
    static let variableToken = NSAttributedString.Key("RawdogVariableToken")
    /// `NSNumber(bool:)`: whether the token resolves as an environment variable or a built-in.
    static let variableResolved = NSAttributedString.Key("RawdogVariableResolved")
}

/// Colors `{{name}}` tokens in a text storage, Xcode-placeholder style:
/// accent-colored name (red when undefined) with dimmed braces. The rounded pill behind the token is
/// drawn by the text view itself (`VariablePillRenderer`) from the token attributes set here.
enum VariableHighlighter {
    static func apply(to storage: NSMutableAttributedString, context: VariableContext, isDark: Bool) {
        let text = storage.string
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        storage.beginEditing()
        defer { storage.endEditing() }

        storage.removeAttribute(.variableToken, range: fullRange)
        storage.removeAttribute(.variableResolved, range: fullRange)
        storage.removeAttribute(.backgroundColor, range: fullRange)
        storage.removeAttribute(.underlineStyle, range: fullRange)
        storage.removeAttribute(.underlineColor, range: fullRange)
        storage.removeAttribute(.toolTip, range: fullRange)

        for token in VariableResolver.tokens(in: text) {
            let resolved = VariableResolver.isResolved(token.name, variables: context.values)
            let color = VariablePillRenderer.color(resolved: resolved)
            storage.addAttributes([
                .foregroundColor: color,
                .variableToken: token.name,
                .variableResolved: NSNumber(value: resolved)
            ], range: token.range)

            // Dim the braces so the name reads first.
            let braceColor = color.withAlphaComponent(0.5)
            if token.range.length >= 4 {
                storage.addAttribute(.foregroundColor, value: braceColor,
                                     range: NSRange(location: token.range.location, length: 2))
                storage.addAttribute(.foregroundColor, value: braceColor,
                                     range: NSRange(location: NSMaxRange(token.range) - 2, length: 2))
            }
        }
    }
}

// MARK: - Geometry

/// Token layout queries that work with both TextKit 2 (default) and TextKit 1 text views.
@MainActor
enum VariableTokenGeometry {
    /// Rects (in the text view's coordinates) covering `range`, one per line fragment.
    static func rects(for range: NSRange, in textView: NSTextView) -> [NSRect] {
        let origin = textView.textContainerOrigin
        var rects: [NSRect] = []

        if let tlm = textView.textLayoutManager {
            guard let textRange = textRange(for: range, in: tlm) else { return [] }
            tlm.enumerateTextSegments(in: textRange, type: .standard, options: [.rangeNotRequired]) { _, frame, _, _ in
                rects.append(frame.offsetBy(dx: origin.x, dy: origin.y))
                return true
            }
        } else if let lm = textView.layoutManager, let container = textView.textContainer {
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            lm.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        return rects
    }

    /// Character range laid out inside `rect` (text view coordinates). Used to draw only visible pills.
    static func characterRange(in rect: NSRect, of textView: NSTextView) -> NSRange {
        let length = textView.textStorage?.length ?? 0
        let all = NSRange(location: 0, length: length)
        let origin = textView.textContainerOrigin
        let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)

        if let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager {
            let docStart = tcm.documentRange.location
            let startLocation = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(local.minY, 0)))?
                .rangeInElement.location ?? docStart
            var endLocation: NSTextLocation = startLocation
            tlm.enumerateTextLayoutFragments(from: startLocation, options: [.ensuresLayout]) { fragment in
                endLocation = fragment.rangeInElement.endLocation
                return fragment.layoutFragmentFrame.maxY < local.maxY
            }
            let start = tcm.offset(from: docStart, to: startLocation)
            let end = tcm.offset(from: docStart, to: endLocation)
            guard start >= 0, end >= start else { return all }
            return NSIntersectionRange(NSRange(location: start, length: end - start), all)
        } else if let lm = textView.layoutManager, let container = textView.textContainer {
            let glyphs = lm.glyphRange(forBoundingRect: local, in: container)
            return lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }
        return all
    }

    private static func textRange(for range: NSRange, in tlm: NSTextLayoutManager) -> NSTextRange? {
        guard let tcm = tlm.textContentManager,
              let start = tcm.location(tcm.documentRange.location, offsetBy: range.location),
              let end = tcm.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }
}

// MARK: - Pill rendering

@MainActor
enum VariablePillRenderer {
    /// How far the pill extends past the token's glyphs on each side.
    static let horizontalPadding: CGFloat = 2

    nonisolated static func color(resolved: Bool) -> NSColor {
        resolved ? .controlAccentColor : .systemRed
    }

    /// Draws a soft rounded pill behind every variable token intersecting `dirtyRect`; the one at
    /// `hovered` gets a clear border. Call from the text view's `draw(_:)` (TextKit 2 renders
    /// glyphs in subviews above it).
    static func drawPills(in textView: NSTextView, dirtyRect: NSRect, hovered: NSRange? = nil) {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        let range = VariableTokenGeometry.characterRange(in: dirtyRect, of: textView)
        guard range.length > 0 else { return }
        let isDark = textView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        storage.enumerateAttribute(.variableToken, in: range) { value, tokenRange, _ in
            guard value != nil else { return }
            let resolved = (storage.attribute(.variableResolved, at: tokenRange.location, effectiveRange: nil) as? NSNumber)?.boolValue ?? false
            let color = color(resolved: resolved)
            // `tokenRange` is clipped to the dirty area, so match by overlap.
            let isHovered = hovered.map { NSIntersectionRange($0, tokenRange).length > 0 } ?? false
            for rect in VariableTokenGeometry.rects(for: tokenRange, in: textView) {
                let pill = rect.insetBy(dx: -horizontalPadding, dy: 0.5)
                guard pill.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
                color.withAlphaComponent(isHovered ? (isDark ? 0.26 : 0.16) : (isDark ? 0.18 : 0.11)).setFill()
                path.fill()
                let lineWidth: CGFloat = isHovered ? 1 : 0.5
                let inset = lineWidth / 2
                let border = NSBezierPath(roundedRect: pill.insetBy(dx: inset, dy: inset), xRadius: 4 - inset, yRadius: 4 - inset)
                border.lineWidth = lineWidth
                color.withAlphaComponent(isHovered ? (isDark ? 0.9 : 0.75) : (isDark ? 0.35 : 0.28)).setStroke()
                border.stroke()
            }
        }
    }
}
