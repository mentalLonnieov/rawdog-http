import SwiftUI
import AppKit

/// Carries the sidebar's split divider on up through the window's toolbar, to the window's top edge.
///
/// The split view draws its divider only below the toolbar, which has a background of its own, so
/// the line stopped there. This draws the missing part in the titlebar, in the divider's color and
/// thickness, following the sidebar as it's resized and hiding while it's collapsed.
/// Place it in the sidebar's background.
struct TitlebarDividerExtension: NSViewRepresentable {
    func makeNSView(context: Context) -> TitlebarDividerAnchorView {
        TitlebarDividerAnchorView()
    }

    func updateNSView(_ nsView: TitlebarDividerAnchorView, context: Context) {
        nsView.updateLine()
    }

    static func dismantleNSView(_ nsView: TitlebarDividerAnchorView, coordinator: ()) {
        nsView.removeLine()
    }
}

/// Sits inside the sidebar to find its split view and the window's titlebar.
final class TitlebarDividerAnchorView: NSView {
    private let line = DividerLineView()
    private weak var splitView: NSSplitView?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else {
            removeLine()
            return
        }
        splitView = Self.enclosingSplitView(of: self)
        if let splitView {
            NotificationCenter.default.addObserver(
                self, selector: #selector(layoutDidChange(_:)),
                name: NSSplitView.didResizeSubviewsNotification, object: splitView
            )
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(layoutDidChange(_:)),
            name: NSWindow.didResizeNotification, object: window
        )
        // The titlebar is set up once the window is on screen; wait for the current pass to end.
        DispatchQueue.main.async { [weak self] in self?.updateLine() }
    }

    override func layout() {
        super.layout()
        updateLine()
    }

    @objc private func layoutDidChange(_ notification: Notification) {
        updateLine()
    }

    func updateLine() {
        guard let window, let splitView,
              let titlebar = window.standardWindowButton(.closeButton)?.superview?.superview,
              let sidebar = splitView.arrangedSubviews.first else {
            line.isHidden = true
            return
        }
        if line.superview !== titlebar {
            line.removeFromSuperview()
            line.autoresizingMask = [.height]
            titlebar.addSubview(line)
        }
        line.color = splitView.dividerColor

        let collapsed = sidebar.isHidden || splitView.isSubviewCollapsed(sidebar) || sidebar.frame.width < 1
        line.isHidden = collapsed
        guard !collapsed else { return }
        let divider = NSRect(x: sidebar.frame.maxX, y: 0, width: splitView.dividerThickness, height: 1)
        let inWindow = splitView.convert(divider, to: nil)
        let x = titlebar.convert(NSPoint(x: inWindow.minX, y: 0), from: nil).x
        line.frame = NSRect(x: x, y: 0, width: inWindow.width, height: titlebar.bounds.height)
    }

    func removeLine() {
        line.removeFromSuperview()
    }

    private static func enclosingSplitView(of view: NSView) -> NSSplitView? {
        var current = view.superview
        while let candidate = current {
            if let split = candidate as? NSSplitView { return split }
            current = candidate.superview
        }
        return nil
    }
}

/// A line colored like the divider below it, resolved when drawn so it follows the window's light
/// or dark appearance. Measured on screen: in light mode the divider is the split view's
/// `dividerColor`, but in dark mode it's drawn black while `dividerColor` comes out a faint white.
private final class DividerLineView: NSView {
    var color: NSColor = .separatorColor {
        didSet { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor.black : color).setFill()
        bounds.fill()
    }
}

/// Reports how far the window's titlebar and toolbar reach down over its content, which a scroll
/// view that runs up to the window's top edge has to clear. Read from the window itself: SwiftUI's
/// geometry inside the sidebar column didn't follow the column's real size.
struct WindowToolbarHeightReader: NSViewRepresentable {
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> ToolbarHeightReaderView {
        let view = ToolbarHeightReaderView()
        view.onChange = { height = $0 }
        return view
    }

    func updateNSView(_ nsView: ToolbarHeightReaderView, context: Context) {
        nsView.onChange = { height = $0 }
    }
}

final class ToolbarHeightReaderView: NSView {
    var onChange: ((CGFloat) -> Void)?
    private var reported: CGFloat?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowDidChange(_:)), name: name, object: window)
        }
        DispatchQueue.main.async { [weak self] in self?.report() }
    }

    override func layout() {
        super.layout()
        report()
    }

    @objc private func windowDidChange(_ notification: Notification) {
        report()
    }

    private func report() {
        guard let window, let content = window.contentView else { return }
        let height = max(content.bounds.height - window.contentLayoutRect.maxY, 0)
        guard height != reported else { return }
        reported = height
        // Not during the layout pass that asked: SwiftUI state can't change in the middle of it.
        DispatchQueue.main.async { [weak self] in self?.onChange?(height) }
    }
}
