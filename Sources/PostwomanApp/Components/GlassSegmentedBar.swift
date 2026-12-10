import SwiftUI

private let glassSegmentedBarSpace = "GlassSegmentedBar"

/// Liquid Glass segmented bar that behaves like the system segmented controls in macOS 26 / iOS 26:
/// - one frosted glass track;
/// - at rest, the selected item sits on a soft highlight *under* the label;
/// - on press/drag, a magnified clear-glass lens appears *above* the labels and refracts them,
///   follows the pointer, and snaps to the nearest item on release.
struct GlassSegmentedBar<Item: Hashable, ItemLabel: View>: View {
    let items: [Item]
    @Binding var selection: Item
    /// Stretch to the available width and split it evenly between the items (e.g. in a sidebar).
    var fillsWidth: Bool = false
    @ViewBuilder let label: (_ item: Item, _ isSelected: Bool) -> ItemLabel

    @State private var frames: [Item: CGRect] = [:]
    @State private var dragX: CGFloat?
    @State private var isPressed = false
    /// Item under the lens while scrubbing; `nil` when not dragging. Drives trackpad haptics.
    @State private var scrubItem: Item?
    @State private var hovered: Item?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(LiquidGlassSetting.key) private var glassEnabled = true

    /// The refracting lens needs real Liquid Glass; without it the resting highlight itself
    /// follows the pointer, like a classic segmented control.
    private var usesLens: Bool { LiquidGlassSetting.isSupported && glassEnabled }

    private var isDragging: Bool { dragX != nil }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.self) { item in
                let isHighlighted = item == highlightedItem
                label(item, isHighlighted)
                    .foregroundStyle(foreground(for: item, highlighted: isHighlighted))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .fixedSize()
                    .frame(maxWidth: fillsWidth ? .infinity : nil)
                    .contentShape(Capsule())
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .named(glassSegmentedBarSpace))
                    } action: { rect in
                        frames[item] = rect
                    }
                    .onHover { hovering in
                        if hovering { hovered = item } else if hovered == item { hovered = nil }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(item == selection ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { selection = item }
            }
        }
        .padding(3)
        .coordinateSpace(name: glassSegmentedBarSpace)
        .background(alignment: .topLeading) { restingHighlight }
        .contentShape(Capsule())
        .gesture(scrubGesture)
        .liquidGlass(interactive: false, in: Capsule())
        // The lens lives above the track and the labels so the glass actually refracts them.
        .overlay(alignment: .topLeading) { lens }
        .pointerCursor(.pointingHand)
        // Micro haptic on a Force Touch trackpad each time the dragged lens crosses into another item.
        // Only fires item → item while scrubbing: not on a plain click, drag start or release.
        .sensoryFeedback(.alignment, trigger: scrubItem) { old, new in
            old != nil && new != nil && old != new
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: selection)
        .animation(.spring(response: 0.22, dampingFraction: 0.86), value: dragX)
        .animation(.spring(response: 0.26, dampingFraction: 0.7), value: isPressed)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    // MARK: Thumb

    /// Soft selection pill under the label, shown while idle.
    @ViewBuilder
    private var restingHighlight: some View {
        if let rect = thumbRect {
            Capsule()
                .fill(Color.primary.opacity(0.10))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(isPressed && usesLens ? 0 : 1)
                .allowsHitTesting(false)
        }
    }

    /// Clear, magnified glass lens shown while the pointer is pressed / scrubbing.
    @ViewBuilder
    private var lens: some View {
        if usesLens, let rect = thumbRect {
            Color.clear
                .frame(width: rect.width, height: rect.height)
                .liquidGlass(.clear, tint: lensNeutralizingTint, interactive: true, in: Capsule())
                .scaleEffect(isPressed ? 1.28 : 0.9)
                .opacity(isPressed ? 1 : 0)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }

    /// `Glass.clear` adds its own milky brightening (≈ +30 luminance in dark mode, clipping to white
    /// in light mode), so the lens looked frosted rather than transparent. A faint dark tint cancels it:
    /// values measured so the lens interior matches the track behind it in each appearance.
    private var lensNeutralizingTint: Color {
        Color.black.opacity(colorScheme == .dark ? 0.30 : 0.06)
    }

    private var thumbRect: CGRect? {
        guard let base = frames[highlightedItem] else { return nil }
        guard let dragX,
              let first = items.first.flatMap({ frames[$0] }),
              let last = items.last.flatMap({ frames[$0] }) else {
            return base
        }
        // While scrubbing the lens follows the pointer, clamped to the track.
        let half = base.width / 2
        let centerX = min(max(dragX, first.minX + half), last.maxX - half)
        return CGRect(x: centerX - half, y: base.minY, width: base.width, height: base.height)
    }

    // MARK: Interaction

    private var highlightedItem: Item {
        if let dragX, let nearest = nearestItem(to: dragX) { return nearest }
        return selection
    }

    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                if !isPressed { isPressed = true }
                if dragX != nil || abs(value.translation.width) > 4 {
                    dragX = value.location.x
                    let current = nearestItem(to: value.location.x)
                    if current != scrubItem { scrubItem = current }
                }
            }
            .onEnded { value in
                let target = nearestItem(to: value.location.x)
                dragX = nil
                scrubItem = nil
                isPressed = false
                if let target, target != selection {
                    selection = target
                }
            }
    }

    private func nearestItem(to x: CGFloat) -> Item? {
        items.min { a, b in
            distance(from: x, to: frames[a]) < distance(from: x, to: frames[b])
        }
    }

    private func distance(from x: CGFloat, to rect: CGRect?) -> CGFloat {
        guard let rect else { return .greatestFiniteMagnitude }
        if rect.minX...rect.maxX ~= x { return 0 }
        return min(abs(x - rect.minX), abs(x - rect.maxX))
    }

    private func foreground(for item: Item, highlighted: Bool) -> AnyShapeStyle {
        if highlighted { return AnyShapeStyle(Color.accentColor) }
        if hovered == item { return AnyShapeStyle(Color.primary) }
        // Nearly as bright as the hovered label: `.secondary` read too dim on the glass track.
        return AnyShapeStyle(Color.primary.opacity(0.82))
    }
}
