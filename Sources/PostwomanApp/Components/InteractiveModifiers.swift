import SwiftUI
import AppKit

enum PointerCursorKind: Sendable {
    case arrow
    case pointingHand
    case iBeam
    case resizeUpDown

    @MainActor
    var nsCursor: NSCursor {
        switch self {
        case .arrow: return .arrow
        case .pointingHand: return .pointingHand
        case .iBeam: return .iBeam
        case .resizeUpDown: return .resizeUpDown
        }
    }
}

// MARK: - Cursor Modifiers

private struct PointerCursorModifier: ViewModifier {
    let kind: PointerCursorKind
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(resolvedPointerStyle)
        } else {
            content.modifier(LegacyCursorModifier(kind: kind, isEnabled: isEnabled))
        }
    }

    @available(macOS 15.0, *)
    private var resolvedPointerStyle: PointerStyle {
        guard isEnabled else { return .default }
        switch kind {
        case .arrow:
            return .default
        case .pointingHand:
            return .link
        case .iBeam:
            return .horizontalText
        case .resizeUpDown:
            return .rowResize
        }
    }
}

private struct LegacyCursorModifier: ViewModifier {
    let kind: PointerCursorKind
    let isEnabled: Bool
    @State private var didPush = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                guard isEnabled else {
                    popIfNeeded()
                    return
                }
                if hovering {
                    if !didPush {
                        kind.nsCursor.push()
                        didPush = true
                    }
                } else {
                    popIfNeeded()
                }
            }
            .onDisappear {
                popIfNeeded()
            }
    }

    private func popIfNeeded() {
        if didPush {
            NSCursor.pop()
            didPush = false
        }
    }
}

// MARK: - Hover Highlight Modifiers

private struct HoverPillHighlightModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isSelected: Bool
    let isDestructive: Bool
    let mutedWhenIdle: Bool
    let useGlassWhenSelected: Bool
    let isEnabled: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glassActive = useGlassWhenSelected && isSelected && isEnabled

        content
            .foregroundStyle(resolvedForeground)
            .background(shape.fill(glassActive ? .clear : backgroundColor))
            .overlay(shape.strokeBorder(glassActive ? .clear : borderColor, lineWidth: 1))
            .liquidGlass(
                tint: Color.accentColor.opacity(isHovering ? 0.26 : 0.18),
                interactive: true,
                isEnabled: glassActive,
                in: shape
            )
            .contentShape(shape)
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.smooth(duration: 0.22), value: isSelected)
            .pointerCursor(isEnabled ? .pointingHand : .arrow, enabled: isEnabled)
    }

    private var resolvedForeground: AnyShapeStyle {
        if isSelected {
            return AnyShapeStyle(Color.accentColor)
        }
        if isEnabled && isHovering {
            return AnyShapeStyle(isDestructive ? Color.red : Color.primary)
        }
        if mutedWhenIdle {
            return AnyShapeStyle(Color.secondary)
        }
        return AnyShapeStyle(HierarchicalShapeStyle.primary)
    }

    private var backgroundColor: Color {
        guard isEnabled else { return .clear }
        if isSelected {
            return Color.accentColor.opacity(isHovering ? 0.24 : 0.15)
        }
        if isHovering {
            return isDestructive ? Color.red.opacity(0.16) : Color.primary.opacity(0.12)
        }
        return .clear
    }

    private var borderColor: Color {
        guard isEnabled else { return .clear }
        if isSelected {
            return Color.accentColor.opacity(isHovering ? 0.35 : 0.18)
        }
        if isHovering {
            return isDestructive ? Color.red.opacity(0.30) : Color.primary.opacity(0.14)
        }
        return .clear
    }
}

private struct HoverControlHighlightModifier: ViewModifier {
    let isEnabled: Bool
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .brightness(isEnabled && isHovering ? 0.08 : 0)
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .pointerCursor(isEnabled ? .pointingHand : .arrow, enabled: isEnabled)
    }
}

extension View {
    /// Sets a macOS pointer cursor (`pointingHand`, `iBeam`, `arrow`) natively.
    func pointerCursor(_ kind: PointerCursorKind = .pointingHand, enabled: Bool = true) -> some View {
        modifier(PointerCursorModifier(kind: kind, isEnabled: enabled))
    }

    /// Adds visible hover background/border feedback and pointing-hand cursor.
    /// Apply directly to the outer Button/interactive view (not inside `label:`).
    func hoverHighlight(
        cornerRadius: CGFloat = 6,
        isSelected: Bool = false,
        isDestructive: Bool = false,
        mutedWhenIdle: Bool = false,
        useGlassWhenSelected: Bool = false,
        enabled: Bool = true
    ) -> some View {
        modifier(HoverPillHighlightModifier(
            cornerRadius: cornerRadius,
            isSelected: isSelected,
            isDestructive: isDestructive,
            mutedWhenIdle: mutedWhenIdle,
            useGlassWhenSelected: useGlassWhenSelected,
            isEnabled: enabled
        ))
    }

    /// Adds subtle brightness hover feedback + pointing-hand cursor for bordered/prominent buttons.
    func hoverControl(enabled: Bool = true) -> some View {
        modifier(HoverControlHighlightModifier(isEnabled: enabled))
    }
}
