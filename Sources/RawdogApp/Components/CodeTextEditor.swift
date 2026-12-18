import SwiftUI
import AppKit
import RawdogCore

private final class CodeNSTextView: NSTextView {
    var allowLineComments: Bool = false
    lazy var variableHover = VariableHoverTracker(textView: self)
    /// The line-number gutter, when the editor shows one.
    weak var lineNumberRuler: LineNumberRulerView?

    /// Every editor alive, so Find can pick one when none has focus.
    static let all = NSHashTable<CodeNSTextView>.weakObjects()
    /// The editor focused last; Find goes back to it while its find bar has focus.
    static weak var lastFocused: CodeNSTextView?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        Self.register(self)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        Self.register(self)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        Self.register(self)
    }

    private static func register(_ view: CodeNSTextView) {
        all.add(view)
        CodeFind.hideWrapIndicator
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            Self.lastFocused = self
            scheduleCaretUpdate()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { scheduleCaretUpdate() }
        return resigned
    }

    // MARK: Matching brackets

    /// How brackets in strings and comments are skipped; nil turns the highlight off.
    var bracketSyntax: BracketMatcher.Syntax? {
        didSet { if bracketSyntax != oldValue { scheduleCaretUpdate() } }
    }
    /// The pair next to the caret, highlighted while the editor has focus.
    private var bracketMatch: BracketMatcher.Match?
    /// Where the highlight is drawn. Only `updateBracketMatch` changes it, and it marks both the old
    /// and the new rects for display, so nothing painted is ever left behind.
    private var bracketRects: [NSRect] = []
    private var caretUpdateScheduled = false

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        scheduleCaretUpdate()
    }

    /// Runs once the current edit or selection change is over, when the layout is up to date.
    /// Queued on the run loop in its common modes rather than on the main dispatch queue: that queue
    /// isn't drained while a click is being tracked, yet the view redraws then.
    private func scheduleCaretUpdate() {
        guard !caretUpdateScheduled else { return }
        caretUpdateScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            // The main run loop runs its blocks on the main thread.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.caretUpdateScheduled = false
                self.updateBracketMatch()
                self.updateCurrentLine()
            }
        }
    }

    private func updateBracketMatch() {
        var match: BracketMatcher.Match?
        if let syntax = bracketSyntax,
           let window, window.firstResponder === self,
           !hasMarkedText(),
           selectedRanges.count == 1,
           let selection = selectedRanges.first?.rangeValue,
           selection.length == 0,
           let storage = textStorage {
            match = BracketMatcher.match(in: storage.mutableString, caret: selection.location, syntax: syntax)
        }
        let oldRects = bracketRects
        bracketMatch = match
        bracketRects = currentBracketRects()
        // Same pair, same place: nothing to redraw. A resize may have moved it, hence the rects.
        guard bracketRects != oldRects else { return }
        for rect in oldRects + bracketRects { setNeedsDisplay(rect) }
    }

    private func eraseBracketHighlight() {
        for rect in bracketRects { setNeedsDisplay(rect) }
        bracketRects = []
    }

    private func currentBracketRects() -> [NSRect] {
        guard let match = bracketMatch,
              let length = textStorage?.length,
              match.open < length, match.close < length else { return [] }
        return [match.open, match.close].flatMap { offset in
            VariableTokenGeometry.rects(for: NSRange(location: offset, length: 1), in: self)
                .map { $0.insetBy(dx: -1.5, dy: 0).integral }
        }
    }

    private func drawBracketHighlight(in dirtyRect: NSRect) {
        guard !bracketRects.isEmpty else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for rect in bracketRects where rect.intersects(dirtyRect) {
            let box = rect.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
            // Yellow, like Xcode's matching-delimiter highlight.
            NSColor.systemYellow.withAlphaComponent(isDark ? 0.38 : 0.45).setFill()
            path.fill()
            path.lineWidth = 1
            NSColor.systemYellow.withAlphaComponent(isDark ? 0.85 : 0.95).setStroke()
            path.stroke()
        }
    }

    // MARK: Current line

    /// Where the current line is highlighted. Only `updateCurrentLine` changes it, and it marks both
    /// the old and the new rect for display. Drawing never recomputes it: a draw that ran before the
    /// update used to store the new line without erasing the old one, which then stayed highlighted.
    private(set) var currentLineRect: NSRect?

    private func updateCurrentLine() {
        let rect = computeCurrentLineRect()
        guard rect != currentLineRect else { return }
        if let old = currentLineRect { setNeedsDisplay(old) }
        currentLineRect = rect
        if let rect { setNeedsDisplay(rect) }
        // The gutter shows the caret's line number in full strength.
        lineNumberRuler?.needsDisplay = true
    }

    /// The whole line the caret is on, wrapped parts included, across the full width; nil when
    /// the editor isn't focused or the selection spans lines.
    private func computeCurrentLineRect() -> NSRect? {
        guard isEditable,
              let window, window.firstResponder === self,
              selectedRanges.count == 1,
              let selection = selectedRanges.first?.rangeValue,
              let storage = textStorage else { return nil }
        let text = storage.mutableString
        let paragraph = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        var end = NSMaxRange(paragraph)
        while end > paragraph.location, [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
        guard NSMaxRange(selection) <= end else { return nil }

        let line = NSRange(location: paragraph.location, length: end - paragraph.location)
        let rects = VariableTokenGeometry.rects(for: line, in: self)
        guard let minY = rects.map(\.minY).min(), let maxY = rects.map(\.maxY).max(), maxY > minY else { return nil }
        return NSRect(x: bounds.minX, y: minY, width: bounds.width, height: maxY - minY).integral
    }

    private func drawCurrentLine(in dirtyRect: NSRect) {
        guard let rect = currentLineRect, rect.intersects(dirtyRect) else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (isDark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.05)).setFill()
        rect.intersection(dirtyRect).fill(using: .sourceOver)
    }

    /// A resize may rewrap the text, moving the highlights.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleCaretUpdate()
        lineNumberRuler?.needsDisplay = true
    }

    /// On screen in `window`: not hidden (e.g. behind another tab) and not scrolled out of sight.
    func isShown(in window: NSWindow) -> Bool {
        self.window === window && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    }

    override func draw(_ dirtyRect: NSRect) {
        drawCurrentLine(in: dirtyRect)
        drawBracketHighlight(in: dirtyRect)
        if variableHover.isEnabled {
            VariablePillRenderer.drawPills(in: self, dirtyRect: dirtyRect, hovered: variableHover.hoveredRange)
        }
        super.draw(dirtyRect)
    }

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
        // The old offsets may point at other characters now.
        if bracketMatch != nil {
            eraseBracketHighlight()
            bracketMatch = nil
        }
        scheduleCaretUpdate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { variableHover.invalidate() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if allowLineComments,
           isEditable,
           window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "/" {
            toggleComments()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func toggleComments() {
        let currentRange = selectedRange()
        let result = JSONFormatter.toggleLineComments(in: string, selectedRange: currentRange)
        let fullRange = NSRange(location: 0, length: (string as NSString).length)
        if shouldChangeText(in: fullRange, replacementString: result.newText) {
            textStorage?.replaceCharacters(in: fullRange, with: result.newText)
            didChangeText()
            setSelectedRange(result.newSelectedRange)
        }
    }
}

/// Line numbers beside a `CodeNSTextView`: one per line of text, not per wrapped row, with the
/// caret's line in full strength while the current line is highlighted. Positions come from
/// TextKit 2 layout fragments, one per paragraph, so only the visible ones are laid out.
private final class LineNumberRulerView: NSRulerView {
    private weak var textView: CodeNSTextView?
    /// Where each line starts, as UTF-16 offsets; the last one is the text's length when the text
    /// ends with a line break, since the caret can sit on that empty line.
    private var lineStarts: [Int] = [0]
    private var lineStartsAreValid = false
    private var refreshScheduled = false

    private static let leadingPadding: CGFloat = 10
    private static let trailingPadding: CGFloat = 4

    init(textView: CodeNSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        // No clientView on purpose: the ruler only reads the layout, and a client would be asked
        // about markers and paragraph styles.
        NotificationCenter.default.addObserver(
            self, selector: #selector(gutterTextStorageDidEdit(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage
        )
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(gutterClipViewDidScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        updateThickness()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    @objc private func gutterTextStorageDidEdit(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage else { return }
        if storage.editedMask.contains(.editedCharacters) { lineStartsAreValid = false }
        // The layout isn't updated yet, and resizing the gutter mid-edit would resize the text view:
        // both wait until the edit is over.
        scheduleRefresh()
    }

    @objc private func gutterClipViewDidScroll(_ notification: Notification) {
        needsDisplay = true
    }

    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshScheduled = false
                self.updateThickness()
                self.needsDisplay = true
            }
        }
    }

    private var numberFont: NSFont {
        let size = textView?.font?.pointSize ?? 12.5
        return NSFont.monospacedDigitSystemFont(ofSize: max(size - 1, 8), weight: .regular)
    }

    /// Wide enough for the largest number, and never narrower than two digits.
    private func updateThickness() {
        let digits = max(String(currentLineStarts().count).count, 2)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let thickness = ceil(CGFloat(digits) * digitWidth + Self.leadingPadding + Self.trailingPadding)
        if ruleThickness != thickness { ruleThickness = thickness }
    }

    private func currentLineStarts() -> [Int] {
        guard !lineStartsAreValid else { return lineStarts }
        lineStartsAreValid = true
        lineStarts = [0]
        guard let text = textView?.textStorage?.mutableString else { return lineStarts }
        let length = text.length
        var position = 0
        // Paragraph breaks, as TextKit splits the text: \n, \r, \r\n, U+0085 and U+2029.
        while position < length {
            var end = 0
            var contentsEnd = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))
            if end < length {
                lineStarts.append(end)
            } else if contentsEnd < end {
                lineStarts.append(length)
            }
            position = max(end, position + 1)
        }
        return lineStarts
    }

    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView else { return }
        let starts = currentLineStarts()
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let baselines = textView.textLayoutManager != nil
            ? Self.textKit2Baselines(of: textView, in: visible, starts: starts)
            : Self.textKit1Baselines(of: textView, in: visible, starts: starts)

        var caretLine: Int?
        if textView.currentLineRect != nil, let caret = textView.selectedRanges.first?.rangeValue.location {
            caretLine = Self.index(ofLineContaining: caret, in: starts)
        }
        let font = numberFont
        for (line, baseline) in baselines {
            let color: NSColor = line == caretLine ? .labelColor : .tertiaryLabelColor
            let label = String(line + 1) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let width = label.size(withAttributes: attributes).width
            let y = convert(NSPoint(x: 0, y: baseline + origin.y), from: textView).y
            let x = bounds.width - Self.trailingPadding - width
            // Without .usesLineFragmentOrigin the rect's origin is the baseline.
            label.draw(with: NSRect(x: x, y: y, width: width, height: 0), options: [], attributes: attributes)
        }
    }

    /// The visible lines and their baselines, in text container coordinates, laid out by TextKit 1.
    private static func textKit1Baselines(of textView: NSTextView, in visible: NSRect, starts: [Int]) -> [(Int, CGFloat)] {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return [] }
        var result: [(Int, CGFloat)] = []
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphRange, _ in
            let offset = layoutManager.characterIndexForGlyph(at: glyphRange.location)
            guard let line = index(ofLineStartingAt: offset, in: starts) else { return }
            result.append((line, fragment.minY + layoutManager.location(forGlyphAt: glyphRange.location).y))
        }
        // The empty line after a final line break, or the only line of an empty text.
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty, extra.intersects(visible), result.last?.0 != starts.count - 1 {
            let font = textView.typingAttributes[.font] as? NSFont ?? textView.font ?? .systemFont(ofSize: 12)
            result.append((starts.count - 1, extra.minY + layoutManager.defaultBaselineOffset(for: font)))
        }
        return result
    }

    /// The same for TextKit 2, whose layout fragments are one per paragraph.
    private static func textKit2Baselines(of textView: NSTextView, in visible: NSRect, starts: [Int]) -> [(Int, CGFloat)] {
        guard let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return [] }
        let length = textView.textStorage?.length ?? 0
        let documentStart = contentManager.documentRange.location
        var result: [(Int, CGFloat)] = []
        // The viewport is already laid out; starting there keeps a long text from being laid out
        // from its first line when the fragment at the top isn't known yet.
        let start = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: max(visible.minY, 0)))?.rangeInElement.location
            ?? layoutManager.textViewportLayoutController.viewportRange?.location
            ?? documentStart
        var baselineOffset: CGFloat?
        var lastLineTop: CGFloat?
        var drewLastLine = false
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.minY <= visible.maxY else { return false }
            let offset = layoutManager.offset(from: documentStart, to: fragment.rangeInElement.location)
            if let first = fragment.textLineFragments.first, let line = index(ofLineStartingAt: offset, in: starts) {
                baselineOffset = first.glyphOrigin.y
                if frame.maxY >= visible.minY {
                    result.append((line, frame.minY + first.typographicBounds.minY + first.glyphOrigin.y))
                }
                if line == starts.count - 1 { drewLastLine = true }
            }
            // The empty line after a final line break may come as an extra line fragment.
            if let extra = fragment.textLineFragments.last, fragment.textLineFragments.count > 1,
               extra.characterRange.length == 0 {
                lastLineTop = frame.minY + extra.typographicBounds.minY
            } else {
                lastLineTop = frame.maxY
            }
            return true
        }
        if !drewLastLine, starts.last == length, let top = lastLineTop ?? (length == 0 ? 0 : nil),
           top <= visible.maxY {
            let font = textView.font ?? .systemFont(ofSize: 12)
            result.append((starts.count - 1, top + (baselineOffset ?? font.ascender)))
        }
        return result
    }

    private static func index(ofLineStartingAt offset: Int, in starts: [Int]) -> Int? {
        let index = index(ofLineContaining: offset, in: starts)
        return starts[index] == offset ? index : nil
    }

    /// The last line that starts at or before `offset`.
    private static func index(ofLineContaining offset: Int, in starts: [Int]) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

/// Native NSTextView-backed code editor & viewer.
/// Disables macOS smart quotes/dashes so JSON and raw payloads stay valid,
/// and supports fast attributed-string rendering + native find bar (`Cmd+F`).
struct CodeTextEditor: NSViewRepresentable {
    enum Syntax {
        case plain, json, javaScript, markup

        var bracketSyntax: BracketMatcher.Syntax {
            switch self {
            case .json: .json
            case .javaScript: .javaScript
            case .plain, .markup: .plain
            }
        }

        var allowsLineComments: Bool { self == .json || self == .javaScript }
    }

    @Binding var text: String
    var isEditable = true
    var syntax: Syntax = .plain
    var fontSize: CGFloat = 12.5
    var highlightVariables = false
    var showsLineNumbers = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.variableContext) private var variableContext
    @Environment(\.variableActions) private var variableActions

    private static let maxHighlightUTF8Length = 450_000
    private static let highlightWhileTypingUTF16Limit = 32_768

    private struct HighlightStyle: Equatable {
        var syntax: Syntax
        var isDark: Bool
        var fontSize: CGFloat
        var variables: VariableContext?

        var hasHighlighting: Bool { syntax != .plain || variables != nil }
    }

    private var highlightStyle: HighlightStyle {
        HighlightStyle(syntax: syntax, isDark: colorScheme == .dark, fontSize: fontSize,
                       variables: highlightVariables ? variableContext : nil)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = CodeNSTextView()
        textView.allowLineComments = isEditable && syntax.allowsLineComments
        textView.bracketSyntax = syntax.bracketSyntax
        textView.delegate = context.coordinator
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = isEditable
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        // Critical for code/JSON editing on macOS
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false

        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        configureVariableHover(textView)
        configureLineNumbers(scrollView, textView)

        context.coordinator.replaceText(in: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? CodeNSTextView else { return }

        textView.isEditable = isEditable
        textView.allowsUndo = isEditable
        textView.allowLineComments = isEditable && syntax.allowsLineComments
        textView.bracketSyntax = syntax.bracketSyntax
        configureVariableHover(textView)
        configureLineNumbers(scrollView, textView)

        if textView.string != text {
            context.coordinator.replaceText(in: textView)
        } else if context.coordinator.needsStyleUpdate {
            context.coordinator.refreshStyle(in: textView)
        }
    }

    private func configureLineNumbers(_ scrollView: NSScrollView, _ textView: CodeNSTextView) {
        if showsLineNumbers, textView.lineNumberRuler == nil {
            let ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
            scrollView.verticalRulerView = ruler
            textView.lineNumberRuler = ruler
        }
        scrollView.hasVerticalRuler = showsLineNumbers
        scrollView.rulersVisible = showsLineNumbers
    }

    private func configureVariableHover(_ textView: CodeNSTextView) {
        textView.variableHover.isEnabled = highlightVariables
        textView.variableHover.context = variableContext
        textView.variableHover.actions = variableActions
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextEditor
        private var isReplacingText = false
        private var lastStyle: HighlightStyle?
        private var hasHighlightedText = false
        private var highlightTask: Task<Void, Never>?

        var needsStyleUpdate: Bool { lastStyle != parent.highlightStyle }

        init(_ parent: CodeTextEditor) {
            self.parent = parent
        }

        func replaceText(in textView: NSTextView) {
            guard let storage = textView.textStorage else { return }
            isReplacingText = true
            defer { isReplacingText = false }
            let selection = textView.selectedRanges
            refreshStyle(in: textView, replacingText: parent.text)

            if parent.isEditable {
                let valid = selection.filter { value in
                    let range = value.rangeValue
                    return range.location <= storage.length && range.length <= storage.length - range.location
                }
                if !valid.isEmpty { textView.selectedRanges = valid }
            }
        }

        func refreshStyle(in textView: NSTextView, replacingText: String? = nil) {
            highlightTask?.cancel()
            highlightTask = nil
            applyStyle(parent.highlightStyle, to: textView, force: true, replacingText: replacingText)
        }

        func textDidChange(_ notification: Notification) {
            guard !isReplacingText, let textView = notification.object as? NSTextView else { return }
            let newText = textView.string
            if parent.text != newText { parent.text = newText }

            highlightTask?.cancel()
            highlightTask = nil
            guard !textView.hasMarkedText(), let storage = textView.textStorage,
                  let style = lastStyle, style.hasHighlighting,
                  storage.length <= CodeTextEditor.maxHighlightUTF8Length || hasHighlightedText else { return }
            if storage.length <= CodeTextEditor.highlightWhileTypingUTF16Limit {
                applyStyle(style, to: textView, utf8Length: newText.utf8.count)
                return
            }

            // Coalesce edits in large documents; a full TextKit recolor can block the next keystroke.
            highlightTask = Task { [weak self, weak textView] in
                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    return
                }
                guard let self, let textView, !textView.hasMarkedText() else { return }
                self.highlightTask = nil
                self.applyStyle(style, to: textView)
            }
        }

        private func applyStyle(
            _ style: HighlightStyle,
            to textView: NSTextView,
            force: Bool = false,
            replacingText: String? = nil,
            utf8Length: Int? = nil
        ) {
            guard let storage = textView.textStorage else { return }
            let limit = CodeTextEditor.maxHighlightUTF8Length
            let highlight = style.hasHighlighting && (replacingText.map { $0.utf8.count <= limit }
                ?? (storage.length <= limit && (utf8Length ?? storage.string.utf8.count) <= limit))
            guard force || highlight || hasHighlightedText else { return }
            lastStyle = style
            hasHighlightedText = highlight

            let font = NSFont.monospacedSystemFont(ofSize: style.fontSize, weight: .regular)
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
            storage.beginEditing()
            if let replacingText {
                storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: replacingText)
            }
            switch highlight ? style.syntax : .plain {
            case .json: JSONSyntaxHighlighter.applyHighlight(to: storage, font: font, isDark: style.isDark)
            case .javaScript: JavaScriptSyntaxHighlighter.applyHighlight(to: storage, font: font, isDark: style.isDark)
            case .markup: MarkupSyntaxHighlighter.applyHighlight(to: storage, font: font, isDark: style.isDark)
            case .plain: storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            }
            if highlight, let variables = style.variables {
                VariableHighlighter.apply(to: storage, context: variables, isDark: style.isDark)
            }
            storage.endEditing()
            textView.typingAttributes = base
            if force || style.variables != nil { textView.needsDisplay = true }
        }
    }
}

/// Routes the Find menu (⌘F, ⌘G, ⇧⌘G…) to a code editor's find bar, even when the focus is
/// elsewhere (the URL bar, a table), so ⌘F searches the request or response body like in a browser.
@MainActor
enum CodeFind {
    /// Turns off the big "wrapped around" arrow AppKit's find bar flashes over the text when a
    /// search passes the end and starts again from the top; it fired on the very first match,
    /// since the search starts at the caret. There is no public switch, so the private method
    /// that shows it is replaced with one that does nothing, and only if it is there.
    static let hideWrapIndicator: Void = {
        let selector = NSSelectorFromString("_showWrapIndicatorForward:")
        guard let finderClass = NSClassFromString("_NSTextFinderImpl"),
              let method = class_getInstanceMethod(finderClass, selector),
              method_getNumberOfArguments(method) == 3 else { return } // self, _cmd, forward
        let doNothing: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        method_setImplementation(method, imp_implementationWithBlock(doNothing))
    }()

    static func perform(_ action: NSTextFinder.Action) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let textView = target(in: window) else {
            NSSound.beep()
            return
        }
        if window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
        // NSTextFinder reads the action from the sender's tag.
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    /// The editor to search, in order: the focused one; the one under the pointer; the one focused
    /// last (its find bar may have the focus now); the response body; any editor on screen.
    private static func target(in window: NSWindow) -> CodeNSTextView? {
        if let focused = window.firstResponder as? CodeNSTextView, focused.isShown(in: window) {
            return focused
        }
        let shown = CodeNSTextView.all.allObjects.filter { $0.isShown(in: window) }
        let pointer = window.mouseLocationOutsideOfEventStream
        if let hovered = shown.first(where: { view in
            let scrollView = view.enclosingScrollView ?? view
            return scrollView.convert(scrollView.bounds, to: nil).contains(pointer)
        }) {
            return hovered
        }
        if let last = CodeNSTextView.lastFocused, last.isShown(in: window) {
            return last
        }
        // Read-only editors are the response; it is what people search most.
        return shown.first(where: { !$0.isEditable }) ?? shown.first
    }
}
