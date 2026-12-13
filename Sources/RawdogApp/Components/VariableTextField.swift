import SwiftUI
import AppKit

/// Single-line text field backed by `NSTextView` so `{{variables}}` can be highlighted inline
/// (SwiftUI `TextField` cannot style ranges). Behaves like a plain text field:
/// Return submits, Tab / Shift-Tab move focus, pasted newlines become spaces, undo works.
struct VariableTextField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String = ""
    var font: NSFont = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    /// Increment to move keyboard focus into the field.
    var focusTrigger: Int = 0
    var onFocusChange: ((Bool) -> Void)? = nil
    var onSubmit: (() -> Void)? = nil
    /// Called with the pasteboard text on ⌘V; return true to take over the paste.
    var onPasteText: ((String, UndoManager?) -> Bool)? = nil
    /// Extra margin around the field (its padding / chrome) where a click keeps the focus
    /// instead of dismissing it.
    var focusAreaInset = CGSize(width: 8, height: 6)

    @Environment(\.variableContext) private var variableContext
    @Environment(\.variableActions) private var variableActions
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none

        let textView = SingleLineTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        // Room for the variable pill to extend past the first / last glyph without being clipped.
        textView.textContainerInset = NSSize(width: VariablePillRenderer.horizontalPadding, height: 0)
        textView.textContainer?.lineFragmentPadding = 0

        // Single line that scrolls horizontally instead of wrapping.
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width, .height]  // fill the field so clicks anywhere place the caret
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.maximumNumberOfLines = 1
        textView.textContainer?.lineBreakMode = .byClipping

        textView.font = font
        textView.placeholder = placeholder
        textView.focusAreaInset = focusAreaInset
        textView.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.parent.onSubmit?() }
        textView.onPasteText = { [weak coordinator = context.coordinator] text, undoManager in
            coordinator?.parent.onPasteText?(text, undoManager) ?? false
        }
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.parent.onFocusChange?(focused)
        }

        textView.variableHover.isEnabled = true
        textView.variableHover.context = variableContext
        textView.variableHover.actions = variableActions

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastFocusTrigger = focusTrigger
        context.coordinator.setText(text, in: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }

        textView.placeholder = placeholder
        textView.focusAreaInset = focusAreaInset
        textView.variableHover.context = variableContext
        textView.variableHover.actions = variableActions
        if textView.font != font {
            textView.font = font
            coordinator.highlight(textView)
        }

        if textView.string != text {
            coordinator.setText(text, in: textView)
        } else if coordinator.lastContext != variableContext || coordinator.lastIsDark != (colorScheme == .dark) {
            coordinator.highlight(textView)
        }

        if focusTrigger != coordinator.lastFocusTrigger {
            coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
                textView.selectAll(nil)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let layout = NSLayoutManager()
        let height = ceil(layout.defaultLineHeight(for: font))
        return CGSize(width: proposal.width ?? 120, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: VariableTextField
        weak var textView: SingleLineTextView?
        var lastContext = VariableContext()
        var lastIsDark = false
        var lastFocusTrigger = 0
        private var isProgrammaticUpdate = false

        init(_ parent: VariableTextField) {
            self.parent = parent
        }

        func setText(_ text: String, in textView: SingleLineTextView) {
            isProgrammaticUpdate = true
            defer { isProgrammaticUpdate = false }
            let selection = textView.selectedRange()
            textView.string = text
            // A programmatic replacement (e.g. switching request tabs) must not be undoable into another tab.
            if let storage = textView.textStorage {
                textView.undoManager?.removeAllActions(withTarget: storage)
            }
            highlight(textView)
            textView.variableHover.invalidate()
            let length = (text as NSString).length
            if selection.location <= length {
                textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            }
            textView.needsDisplay = true
        }

        func highlight(_ textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            let isDark = parent.colorScheme == .dark
            lastContext = parent.variableContext
            lastIsDark = isDark

            let base: [NSAttributedString.Key: Any] = [
                .font: parent.font,
                .foregroundColor: NSColor.labelColor
            ]
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
            VariableHighlighter.apply(to: storage, context: parent.variableContext, isDark: isDark)
            textView.typingAttributes = base
            textView.needsDisplay = true  // pills are drawn by the view
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView = notification.object as? SingleLineTextView else { return }
            if parent.text != textView.string {
                parent.text = textView.string
            }
            if !textView.hasMarkedText() {
                highlight(textView)
            }
            textView.needsDisplay = true
        }

        /// Keep it single-line: pasted / dropped newlines become spaces.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let replacementString, replacementString.contains(where: \.isNewline) else { return true }
            let flattened = replacementString
                .components(separatedBy: .newlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            textView.insertText(flattened, replacementRange: range)
            return false
        }
    }
}

final class SingleLineTextView: NSTextView {
    var placeholder: String = "" {
        didSet { if placeholder != oldValue { needsDisplay = true } }
    }
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onPasteText: ((String, UndoManager?) -> Bool)?
    var focusAreaInset = CGSize(width: 8, height: 6)
    private var outsideClickMonitor: Any?
    lazy var variableHover = VariableHoverTracker(textView: self)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        variableHover.updateTrackingAreas()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        variableHover.mouseMoved(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        variableHover.mouseExited()
    }

    override func mouseDown(with event: NSEvent) {
        variableHover.mouseDown(event)
        super.mouseDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        variableHover.invalidate()
    }

    override func paste(_ sender: Any?) {
        if handlePasteText() { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if handlePasteText() { return }
        super.pasteAsPlainText(sender)
    }

    private func handlePasteText() -> Bool {
        guard let onPasteText, let text = NSPasteboard.general.string(forType: .string) else { return false }
        return onPasteText(text, undoManager)
    }

    /// Esc leaves the field, like the search field in Safari / Xcode.
    override func cancelOperation(_ sender: Any?) {
        window?.makeFirstResponder(nil)
    }

    override func insertNewline(_ sender: Any?) { onSubmit?() }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { onSubmit?() }
    override func insertLineBreak(_ sender: Any?) { onSubmit?() }
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            installOutsideClickMonitor()
            onFocusChange?(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        // Collapse the selection *before* resigning: changing it afterwards (while the window still
        // reports us as first responder) re-shows the caret, leaving a stale one in this field.
        let selection = selectedRange()
        setSelectedRange(NSRange(location: selection.location, length: 0))
        let accepted = super.resignFirstResponder()
        if accepted {
            removeOutsideClickMonitor()
            onFocusChange?(false)
            // Once focus has actually moved, make sure the insertion indicator is hidden.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.firstResponder !== self else { return }
                self.updateInsertionPointStateAndRestartTimer(false)
            }
        } else {
            setSelectedRange(selection)
        }
        return accepted
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeOutsideClickMonitor()
            variableHover.invalidate()
        }
    }

    // MARK: Click-outside-to-dismiss
    //
    // AppKit never takes focus away on a click into empty space or onto a button (they don't accept
    // first responder), so without this the field would stay focused forever.

    private func installOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleMouseDown(event)
            }
            return event
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handleMouseDown(_ event: NSEvent) {
        guard let window, event.window === window, window.firstResponder === self else { return }
        let container: NSView = enclosingScrollView ?? self
        let point = container.convert(event.locationInWindow, from: nil)
        let focusArea = container.bounds.insetBy(dx: -focusAreaInset.width, dy: -focusAreaInset.height)
        guard !focusArea.contains(point) else { return }

        // Let the click be delivered first: if it lands in another text input, that one takes focus
        // and we must not steal it back. Otherwise drop focus.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.firstResponder === self else { return }
            window.makeFirstResponder(nil)
        }
    }

    /// The system placeholder grey is about 25% white in dark mode, which all but disappears on
    /// the glass fields; dark mode gets a brighter one, still well below typed text.
    private static let placeholderColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.45)
            : .placeholderTextColor
    }

    override func draw(_ dirtyRect: NSRect) {
        VariablePillRenderer.drawPills(in: self, dirtyRect: dirtyRect, hovered: variableHover.hoveredRange)
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: Self.placeholderColor
        ]
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y)
        (placeholder as NSString).draw(at: origin, withAttributes: attrs)
    }
}

extension View {
    /// Rounded input chrome shared by key/value rows and auth fields.
    func inputFieldChrome(cornerRadius: CGFloat = 5) -> some View {
        self
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.separator.opacity(0.5)))
            .pointerCursor(.iBeam)
    }
}
