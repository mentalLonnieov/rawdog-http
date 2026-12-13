import SwiftUI

// MARK: - Liquid Glass (macOS 26+) with graceful fallbacks for macOS 14/15
//
// Usage guidelines (per Apple HIG):
// - Glass belongs to the *control / navigation layer* that floats above content:
//   tab bars, URL bar, primary buttons, badges, toasts.
// - Do not put glass on scrolling content (lists, tables, editors) or stack glass on glass.
// - Group neighbouring glass shapes in `LiquidGlassGroup` so they blend and morph together.
//
// Every surface here honours the Liquid Glass switch in Settings: turned off, macOS 26+ draws the
// same materials and bordered buttons as macOS 14/15.
//
// The Liquid Glass API exists only in the macOS 26 SDK (Xcode 26, Swift 6.2). Every use of it sits
// behind `#if compiler(>=6.2)`, so Xcode 16 still builds the app, just without glass.

/// The Settings switch for Liquid Glass, stored in user defaults.
enum LiquidGlassSetting {
    static let key = "rawdog.liquidGlass"

    /// Whether this build was compiled with the Liquid Glass API (Xcode 26 or later).
    static var isCompiledIn: Bool {
        #if compiler(>=6.2)
        return true
        #else
        return false
        #endif
    }

    /// Whether Liquid Glass can be shown: built with Xcode 26+ and running on macOS 26+.
    static var isSupported: Bool {
        guard isCompiledIn else { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

/// Groups neighboring Liquid Glass surfaces on macOS 26+ so they blend and morph cleanly.
struct LiquidGlassGroup<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content
    @AppStorage(LiquidGlassSetting.key) private var glassEnabled = true

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glassEnabled {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

/// Liquid Glass material variant: `.regular` is frosted, `.clear` is a transparent refracting lens.
enum LiquidGlassVariant: Sendable {
    case regular
    case clear
}

private struct LiquidGlassModifier<S: InsettableShape>: ViewModifier {
    let variant: LiquidGlassVariant
    let tint: Color?
    let interactive: Bool
    let isEnabled: Bool
    let shape: S
    @AppStorage(LiquidGlassSetting.key) private var glassEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glassEnabled {
            // `.identity` keeps the view structure stable when glass is toggled,
            // so selection changes animate/morph instead of re-creating the view.
            content.glassEffect(
                isEnabled ? baseGlass.tint(tint).interactive(interactive) : .identity,
                in: shape
            )
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.ultraThinMaterial.opacity(isEnabled ? 1 : 0), in: shape)
            .background(shape.fill((isEnabled ? tint : nil) ?? .clear))
            .overlay(
                shape.strokeBorder(.white.opacity(isEnabled ? 0.14 : 0), lineWidth: 0.75)
            )
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private var baseGlass: Glass {
        switch variant {
        case .regular: return .regular
        case .clear: return .clear
        }
    }
    #endif
}

private struct LiquidGlassIDModifier<ID: Hashable & Sendable>: ViewModifier {
    let id: ID
    let namespace: Namespace.ID
    @AppStorage(LiquidGlassSetting.key) private var glassEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glassEnabled {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct LiquidGlassButtonStyleModifier: ViewModifier {
    let prominent: Bool
    @AppStorage(LiquidGlassSetting.key) private var glassEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), glassEnabled {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            bordered(content)
        }
        #else
        bordered(content)
        #endif
    }

    @ViewBuilder
    private func bordered(_ content: Content) -> some View {
        if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    /// Applies native macOS 26+ Liquid Glass (`glassEffect`), or an ultraThinMaterial fallback on older
    /// macOS and when Liquid Glass is turned off in Settings.
    func liquidGlass<S: InsettableShape>(
        _ variant: LiquidGlassVariant = .regular,
        tint: Color? = nil,
        interactive: Bool = true,
        isEnabled: Bool = true,
        in shape: S = Capsule()
    ) -> some View {
        modifier(LiquidGlassModifier(variant: variant, tint: tint, interactive: interactive, isEnabled: isEnabled, shape: shape))
    }

    /// Tags a glass surface so it morphs between positions inside a `LiquidGlassGroup` (macOS 26+).
    func liquidGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(LiquidGlassIDModifier(id: id, namespace: namespace))
    }

    /// Applies native `.buttonStyle(.glass)` or `.buttonStyle(.glassProminent)` on macOS 26+.
    func liquidGlassButton(prominent: Bool = false) -> some View {
        modifier(LiquidGlassButtonStyleModifier(prominent: prominent))
    }

    /// Non-interactive tinted glass chip for status/count badges.
    func liquidGlassBadge(tint: Color? = nil, cornerRadius: CGFloat = 6) -> some View {
        liquidGlass(
            tint: tint?.opacity(0.22),
            interactive: false,
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}
