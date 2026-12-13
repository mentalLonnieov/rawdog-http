import AppKit
import ObjectiveC

/// The app's scroll bar: a slim rounded knob with no track.
///
/// With a mouse connected, macOS switches every app to legacy scroll bars: about 15pt wide,
/// always on screen, on a track. `installAppWide()` keeps overlay scroll bars instead, the ones
/// macOS shows with a trackpad: they float over the content, fade out when idle and widen
/// under the pointer. AppKit still runs all of that; this class only draws the knob, thinner.
///
/// Someone who chose "Always" for "Show scroll bars" in System Settings keeps scroll bars that
/// are always visible (legacy style), still slim.
final class ThinScroller: NSScroller {
    /// Room for the widened knob plus its margin. AppKit's overlay scroll bar is 16pt.
    private static let width: CGFloat = 11
    private static let idleThickness: CGFloat = 5
    private static let expandedThickness: CGFloat = 8
    /// Inset from both ends of the knob, so it doesn't touch the corners of the view.
    private static let endInset: CGFloat = 1

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize,
                                      scrollerStyle: NSScroller.Style) -> CGFloat {
        width
    }

    override var isOpaque: Bool { false }

    /// Legacy style draws through here; overlay style draws the knob into its own layer.
    override func draw(_ dirtyRect: NSRect) {
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let isVertical = bounds.height >= bounds.width
        let isOverlay = scrollerStyle == .overlay
        // AppKit's overlay knob is 6pt across, and 11pt once widened under the pointer. Its outer
        // edge stays put, so the slim knob hangs from that edge.
        let across = isVertical ? knob.width : knob.height
        let isExpanded = isOverlay && across > 7
        let thickness = isExpanded ? Self.expandedThickness : Self.idleThickness

        let shape: NSRect
        if isVertical {
            let outerEdge = isOverlay ? knob.maxX : bounds.midX + thickness / 2
            shape = NSRect(x: outerEdge - thickness, y: knob.minY + Self.endInset,
                           width: thickness, height: knob.height - 2 * Self.endInset)
        } else {
            let outerEdge = isOverlay ? knob.maxY : bounds.midY + thickness / 2
            shape = NSRect(x: knob.minX + Self.endInset, y: outerEdge - thickness,
                           width: knob.width - 2 * Self.endInset, height: thickness)
        }
        guard shape.width > 0, shape.height > 0 else { return }

        // The overlay layer is drawn outside the view's own drawing pass, so set the appearance
        // explicitly: labelColor then follows the window's light or dark mode.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.labelColor.withAlphaComponent(isExpanded ? 0.5 : 0.38).setFill()
            NSBezierPath(roundedRect: shape, xRadius: thickness / 2, yRadius: thickness / 2).fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Installing it in every scroll view

extension ThinScroller {
    /// Gives every `NSScrollView` in the app, SwiftUI's `ScrollView` and `List` included, a
    /// `ThinScroller` and overlay scroll bars. SwiftUI doesn't expose its scroll views, so this
    /// hooks `NSScrollView` itself. Call once, before the first window opens.
    @MainActor
    static func installAppWide() {
        guard !isInstalled else { return }
        isInstalled = true
        exchange(#selector(NSScrollView.tile), with: #selector(NSScrollView.rawdog_tile))
        exchange(#selector(setter: NSScrollView.scrollerStyle),
                 with: #selector(NSScrollView.rawdog_setScrollerStyle(_:)))
    }

    @MainActor private static var isInstalled = false

    private static func exchange(_ original: Selector, with replacement: Selector) {
        guard let originalMethod = class_getInstanceMethod(NSScrollView.self, original),
              let replacementMethod = class_getInstanceMethod(NSScrollView.self, replacement)
        else {
            assertionFailure("NSScrollView has no \(original)")
            return
        }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    /// "Show scroll bars: Always" in System Settings. "Automatic" and "When scrolling" both get
    /// overlay scroll bars here.
    static var userWantsScrollBarsAlways: Bool {
        UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always"
    }

    /// A slim replacement for one of AppKit's stock scroll bars; scroll bars of any other class
    /// are someone's custom ones and are left alone.
    fileprivate static func replacement(for scroller: NSScroller?) -> ThinScroller? {
        guard let scroller, type(of: scroller) == NSScroller.self else { return nil }
        let thin = ThinScroller(frame: scroller.frame)
        thin.controlSize = scroller.controlSize
        thin.isHidden = scroller.isHidden
        return thin
    }
}

extension NSScrollView {
    /// Runs as `tile()` (the implementations are exchanged), which AppKit calls whenever the
    /// scroll bars change, so stock scroll bars are swapped out as soon as they appear.
    /// Setting a scroll bar tiles again, which finds nothing left to swap.
    @objc fileprivate func rawdog_tile() {
        if let thin = ThinScroller.replacement(for: verticalScroller) {
            verticalScroller = thin
        }
        if let thin = ThinScroller.replacement(for: horizontalScroller) {
            horizontalScroller = thin
        }
        rawdog_tile() // the original `tile()`
    }

    /// Runs as the `scrollerStyle` setter. AppKit sets the style from the system preference,
    /// at first and again whenever a mouse is plugged in or out.
    @objc fileprivate func rawdog_setScrollerStyle(_ style: NSScroller.Style) {
        rawdog_setScrollerStyle(ThinScroller.userWantsScrollBarsAlways ? style : .overlay)
    }
}
