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
    @Binding var text: String
    var isEditable: Bool = true
    var highlightJSON: Bool = false
    /// Highlight JavaScript (request scripts); takes the place of `highlightJSON`.
    var highlightJavaScript: Bool = false
    /// Highlight HTML / XML (response bodies); takes the place of `highlightJSON`.
    var highlightMarkup: Bool = false
    var fontSize: CGFloat = 12.5
    /// Highlight `{{variables}}` (defined → green, undefined → red) against the active environment.
    var highlightVariables: Bool = false
    /// Number the lines in a gutter on the left.
    var showsLineNumbers: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.variableContext) private var variableContext
    @Environment(\.variableActions) private var variableActions

    /// Above this size highlighting is skipped to keep typing and scrolling instant.
    static let maxHighlightUTF8Length = 450_000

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
        textView.allowLineComments = isEditable && (highlightJSON || highlightJavaScript)
        textView.bracketSyntax = bracketSyntax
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
        context.coordinator.textView = textView
        configureVariableHover(textView)
        configureLineNumbers(scrollView, textView)

        applyContent(to: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? CodeNSTextView else { return }

        textView.isEditable = isEditable
        textView.allowsUndo = isEditable
        textView.allowLineComments = isEditable && (highlightJSON || highlightJavaScript)
        textView.bracketSyntax = bracketSyntax
        configureVariableHover(textView)
        configureLineNumbers(scrollView, textView)

        let needsTextUpdate = textView.string != text
        let needsHighlightUpdate = context.coordinator.lastHighlightJSON != highlightJSON ||
            context.coordinator.lastHighlightJavaScript != highlightJavaScript ||
            context.coordinator.lastHighlightMarkup != highlightMarkup ||
            context.coordinator.lastColorScheme != colorScheme ||
            context.coordinator.lastFontSize != fontSize ||
            context.coordinator.lastHighlightVariables != highlightVariables ||
            (highlightVariables && context.coordinator.lastVariableContext != variableContext)

        if needsTextUpdate {
            applyContent(to: textView, coordinator: context.coordinator)
        } else if needsHighlightUpdate {
            applyHighlightingOnly(to: textView, coordinator: context.coordinator)
        }
    }

    /// Brackets are matched in every editor; strings and comments are skipped in JSON and scripts.
    private var bracketSyntax: BracketMatcher.Syntax {
        if highlightJavaScript { return .javaScript }
        if highlightJSON { return .json }
        return .plain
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

    private func applyContent(to textView: NSTextView, coordinator: Coordinator) {
        coordinator.isProgrammaticUpdate = true
        defer {
            coordinator.isProgrammaticUpdate = false
            coordinator.lastHighlightJSON = highlightJSON
            coordinator.lastHighlightJavaScript = highlightJavaScript
            coordinator.lastHighlightMarkup = highlightMarkup
            coordinator.lastColorScheme = colorScheme
            coordinator.lastFontSize = fontSize
            coordinator.lastHighlightVariables = highlightVariables
            coordinator.lastVariableContext = variableContext
        }

        let selectedRanges = textView.selectedRanges
        let baseFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

        if highlightJSON && text.utf8.count <= 450_000 {
            let attributed = JSONSyntaxHighlighter.highlight(
                text,
                font: baseFont,
                isDark: colorScheme == .dark
            )
            textView.textStorage?.setAttributedString(attributed)
        } else if highlightJavaScript && text.utf8.count <= Self.maxHighlightUTF8Length {
            let attributed = NSMutableAttributedString(string: text, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor])
            JavaScriptSyntaxHighlighter.applyHighlight(to: attributed, font: baseFont, isDark: colorScheme == .dark)
            textView.textStorage?.setAttributedString(attributed)
        } else if highlightMarkup && text.utf8.count <= Self.maxHighlightUTF8Length {
            let attributed = NSMutableAttributedString(string: text, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor])
            MarkupSyntaxHighlighter.applyHighlight(to: attributed, font: baseFont, isDark: colorScheme == .dark)
            textView.textStorage?.setAttributedString(attributed)
        } else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor
            ]
            textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        }
        if highlightVariables, let storage = textView.textStorage, text.utf8.count <= Self.maxHighlightUTF8Length {
            VariableHighlighter.apply(to: storage, context: variableContext, isDark: colorScheme == .dark)
        }
        textView.needsDisplay = true
        textView.typingAttributes = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor
        ]

        // Restore selection if still in bounds
        let length = (textView.string as NSString).length
        let validRanges = selectedRanges.compactMap { val -> NSValue? in
            let r = val.rangeValue
            guard r.location <= length, r.location + r.length <= length else { return nil }
            return val
        }
        if !validRanges.isEmpty && isEditable {
            textView.selectedRanges = validRanges
        }
    }

    private func applyHighlightingOnly(to textView: NSTextView, coordinator: Coordinator) {
        guard let storage = textView.textStorage else { return }
        coordinator.lastHighlightJSON = highlightJSON
        coordinator.lastHighlightJavaScript = highlightJavaScript
        coordinator.lastHighlightMarkup = highlightMarkup
        coordinator.lastColorScheme = colorScheme
        coordinator.lastFontSize = fontSize
        coordinator.lastHighlightVariables = highlightVariables
        coordinator.lastVariableContext = variableContext

        let baseFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        if highlightJSON && storage.length <= 450_000 {
            JSONSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: colorScheme == .dark)
        } else if highlightJavaScript && storage.length <= Self.maxHighlightUTF8Length {
            JavaScriptSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: colorScheme == .dark)
        } else if highlightMarkup && storage.length <= Self.maxHighlightUTF8Length {
            MarkupSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: colorScheme == .dark)
        } else {
            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: NSColor.labelColor
            ], range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        if highlightVariables && storage.length <= Self.maxHighlightUTF8Length {
            VariableHighlighter.apply(to: storage, context: variableContext, isDark: colorScheme == .dark)
        }
        textView.needsDisplay = true
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextEditor
        weak var textView: NSTextView?
        var isProgrammaticUpdate = false
        var lastHighlightJSON = false
        var lastHighlightJavaScript = false
        var lastHighlightMarkup = false
        var lastColorScheme: ColorScheme = .light
        var lastFontSize: CGFloat = 12.5
        var lastHighlightVariables = false
        var lastVariableContext = VariableContext()

        init(_ parent: CodeTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let textView = notification.object as? NSTextView else { return }
            let newText = textView.string
            if parent.text != newText {
                parent.text = newText
            }

            if !textView.hasMarkedText(),
               let storage = textView.textStorage {
                let baseFont = NSFont.monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
                let isDark = parent.colorScheme == .dark
                let withinLimit = newText.utf8.count <= CodeTextEditor.maxHighlightUTF8Length
                if parent.highlightJSON && withinLimit {
                    JSONSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: isDark)
                } else if parent.highlightJavaScript && withinLimit {
                    JavaScriptSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: isDark)
                } else if parent.highlightMarkup && withinLimit {
                    MarkupSyntaxHighlighter.applyHighlight(to: storage, font: baseFont, isDark: isDark)
                } else if parent.highlightVariables && withinLimit {
                    // Plain text: reset colors so a token that stopped being a variable loses its color.
                    storage.beginEditing()
                    storage.setAttributes(
                        [.font: baseFont, .foregroundColor: NSColor.labelColor],
                        range: NSRange(location: 0, length: storage.length)
                    )
                    storage.endEditing()
                }
                if parent.highlightVariables && withinLimit {
                    VariableHighlighter.apply(to: storage, context: parent.variableContext, isDark: isDark)
                    textView.needsDisplay = true
                }
                textView.typingAttributes = [
                    .font: baseFont,
                    .foregroundColor: NSColor.labelColor
                ]
            }
        }
    }
}

enum JSONSyntaxHighlighter {
    static func highlight(_ json: String, font: NSFont, isDark: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: json,
            attributes: [
                .font: font,
                .foregroundColor: NSColor.labelColor
            ]
        )
        applyHighlight(to: result, font: font, isDark: isDark)
        return result
    }

    static func applyHighlight(to storage: NSMutableAttributedString, font: NSFont, isDark: Bool) {
        let json = storage.string
        let ns = json as NSString
        let totalLength = ns.length
        guard totalLength > 0 else { return }

        let keyColor = isDark
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.68, alpha: 1)
        let stringColor = isDark
            ? NSColor(calibratedRed: 0.62, green: 0.85, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.13, green: 0.52, blue: 0.22, alpha: 1)
        let numberColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.74, green: 0.38, blue: 0.05, alpha: 1)
        let keywordColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.62, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.58, green: 0.19, blue: 0.74, alpha: 1)
        let commentColor = isDark
            ? NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.54, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.48, alpha: 1)
        let punctuationColor = NSColor.secondaryLabelColor

        storage.beginEditing()
        defer { storage.endEditing() }

        storage.setAttributes([
            .font: font,
            .foregroundColor: NSColor.labelColor
        ], range: NSRange(location: 0, length: totalLength))

        var i = 0

        while i < totalLength {
            let ch = ns.character(at: i)

            // Line comments (// ...) and block comments (/* ... */)
            if ch == 47, i + 1 < totalLength { // '/'
                let next = ns.character(at: i + 1)
                if next == 47 { // '//'
                    let start = i
                    i += 2
                    while i < totalLength {
                        let c = ns.character(at: i)
                        if c == 10 || c == 13 { break }
                        i += 1
                    }
                    storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: i - start))
                    continue
                } else if next == 42 { // '/*'
                    let start = i
                    i += 2
                    while i < totalLength {
                        if ns.character(at: i) == 42, i + 1 < totalLength, ns.character(at: i + 1) == 47 {
                            i += 2
                            break
                        }
                        i += 1
                    }
                    storage.addAttribute(.foregroundColor, value: commentColor, range: NSRange(location: start, length: i - start))
                    continue
                }
            }

            // String literal (either key or string value)
            if ch == 34 { // '"'
                let start = i
                i += 1
                var escaped = false
                while i < totalLength {
                    let c = ns.character(at: i)
                    if escaped {
                        escaped = false
                    } else if c == 92 { // '\'
                        escaped = true
                    } else if c == 34 { // '"'
                        i += 1
                        break
                    }
                    i += 1
                }
                let range = NSRange(location: start, length: i - start)

                // Peek ahead skipping whitespace for ':' to distinguish object key
                var lookahead = i
                var isKey = false
                while lookahead < totalLength {
                    let lc = ns.character(at: lookahead)
                    if lc == 32 || lc == 9 || lc == 10 || lc == 13 {
                        lookahead += 1
                    } else {
                        isKey = (lc == 58) // ':'
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: isKey ? keyColor : stringColor, range: range)
                continue
            }

            // Punctuation
            if ch == 123 || ch == 125 || ch == 91 || ch == 93 || ch == 58 || ch == 44 {
                storage.addAttribute(.foregroundColor, value: punctuationColor, range: NSRange(location: i, length: 1))
                i += 1
                continue
            }

            // Numbers
            if (ch >= 48 && ch <= 57) || ch == 45 { // 0-9 or '-'
                let start = i
                i += 1
                while i < totalLength {
                    let c = ns.character(at: i)
                    if (c >= 48 && c <= 57) || c == 46 || c == 101 || c == 69 || c == 43 || c == 45 {
                        i += 1
                    } else {
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: numberColor, range: NSRange(location: start, length: i - start))
                continue
            }

            // Booleans & null
            if ch == 116 && i + 4 <= totalLength && ns.substring(with: NSRange(location: i, length: 4)) == "true" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 4))
                i += 4
                continue
            }
            if ch == 102 && i + 5 <= totalLength && ns.substring(with: NSRange(location: i, length: 5)) == "false" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 5))
                i += 5
                continue
            }
            if ch == 110 && i + 4 <= totalLength && ns.substring(with: NSRange(location: i, length: 4)) == "null" {
                storage.addAttribute(.foregroundColor, value: keywordColor, range: NSRange(location: i, length: 4))
                i += 4
                continue
            }

            i += 1
        }
    }
}

/// Colors JavaScript for the script editor: comments, strings (including template literals),
/// numbers, keywords, and the `pm` / `console` globals.
enum JavaScriptSyntaxHighlighter {
    private static let keywords: Set<String> = [
        "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "delete",
        "do", "else", "export", "extends", "finally", "for", "function", "if", "import", "in",
        "instanceof", "let", "new", "of", "return", "switch", "this", "throw", "try", "typeof",
        "var", "void", "while", "yield", "true", "false", "null", "undefined", "NaN", "Infinity"
    ]
    private static let globals: Set<String> = [
        "pm", "console", "postman", "JSON", "Math", "Date", "Object", "Array", "String", "Number",
        "Promise", "responseBody", "responseCode", "tests"
    ]

    static func applyHighlight(to storage: NSMutableAttributedString, font: NSFont, isDark: Bool) {
        let ns = storage.string as NSString
        let length = ns.length
        guard length > 0 else { return }

        let stringColor = isDark
            ? NSColor(calibratedRed: 0.62, green: 0.85, blue: 0.56, alpha: 1)
            : NSColor(calibratedRed: 0.13, green: 0.52, blue: 0.22, alpha: 1)
        let numberColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.74, blue: 0.44, alpha: 1)
            : NSColor(calibratedRed: 0.74, green: 0.38, blue: 0.05, alpha: 1)
        let keywordColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.62, blue: 0.96, alpha: 1)
            : NSColor(calibratedRed: 0.58, green: 0.19, blue: 0.74, alpha: 1)
        let globalColor = isDark
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 1)
            : NSColor(calibratedRed: 0.05, green: 0.36, blue: 0.68, alpha: 1)
        let commentColor = isDark
            ? NSColor(calibratedRed: 0.50, green: 0.56, blue: 0.54, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.50, blue: 0.48, alpha: 1)

        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: length))

        func color(_ start: Int, _ end: Int, _ color: NSColor) {
            storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
        }
        func isIdentifier(_ c: unichar) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95 || c == 36
        }

        var i = 0
        var previousSignificant: unichar = 0
        while i < length {
            let ch = ns.character(at: i)
            let next: unichar = i + 1 < length ? ns.character(at: i + 1) : 0

            if ch == 47 && next == 47 { // //
                let start = i
                while i < length, ns.character(at: i) != 10 { i += 1 }
                color(start, i, commentColor)
                continue
            }
            if ch == 47 && next == 42 { // /*
                let start = i
                i += 2
                while i < length, !(ns.character(at: i) == 42 && i + 1 < length && ns.character(at: i + 1) == 47) { i += 1 }
                i = min(length, i + 2)
                color(start, i, commentColor)
                continue
            }
            if ch == 34 || ch == 39 || ch == 96 { // " ' `
                let start = i
                i += 1
                while i < length {
                    let c = ns.character(at: i)
                    if c == 92 { i += 2; continue }
                    i += 1
                    if c == ch || (ch != 96 && c == 10) { break }
                }
                i = min(i, length)
                color(start, i, stringColor)
                previousSignificant = ch
                continue
            }
            if ch >= 48 && ch <= 57 && !isIdentifier(previousSignificant) {
                let start = i
                while i < length, isIdentifier(ns.character(at: i)) || ns.character(at: i) == 46 { i += 1 }
                color(start, i, numberColor)
                previousSignificant = 48
                continue
            }
            if isIdentifier(ch) {
                let start = i
                while i < length, isIdentifier(ns.character(at: i)) { i += 1 }
                let word = ns.substring(with: NSRange(location: start, length: i - start))
                let afterDot = previousSignificant == 46
                if !afterDot && keywords.contains(word) {
                    color(start, i, keywordColor)
                } else if !afterDot && globals.contains(word) {
                    color(start, i, globalColor)
                }
                previousSignificant = 97
                continue
            }
            if ch != 32 && ch != 9 && ch != 10 && ch != 13 {
                previousSignificant = ch
            }
            i += 1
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
