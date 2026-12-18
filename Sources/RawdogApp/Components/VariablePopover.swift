import SwiftUI
import AppKit
import Observation
import RawdogCore

// MARK: - Model

@MainActor
@Observable
final class VariablePopoverModel {
    let name: String
    let environmentName: String?
    let isDefined: Bool
    let isSecret: Bool
    let dynamicVariable: DynamicVariable?
    private(set) var original: String
    var value: String
    var isFocused = false
    /// Set by Esc: closing must not apply the edit.
    var isCancelled = false
    private(set) var didCommit = false

    init(name: String, context: VariableContext) {
        self.name = name
        environmentName = context.environmentName
        isDefined = context.values[name] != nil
        isSecret = context.secretNames.contains(name)
        dynamicVariable = isDefined ? nil : DynamicVariable(name: name)
        let current = context.values[name] ?? ""
        original = current
        value = current
    }

    var isDirty: Bool { value != original }
    var isResolved: Bool { isDefined || dynamicVariable != nil }
    /// The user is working in the card: it must not auto-close when the pointer leaves.
    var isEditing: Bool { isFocused || isDirty }

    func markCommitted() {
        original = value
        didCommit = true
    }
}

// MARK: - View

/// Hover card for a `{{variable}}`, Postman-style: shows the value and edits it in place.
struct VariablePopoverView: View {
    @Bindable var model: VariablePopoverModel
    let onCommit: () -> Void
    /// Applies the edit without closing the card: the field lost focus, like leaving a field in Postman.
    let onApply: () -> Void
    let onOpenEnvironments: () -> Void
    let onHover: (Bool) -> Void

    @FocusState private var fieldFocused: Bool
    @State private var revealSecret = false
    /// `.key` only once the user clicks into the card; hover never makes it key.
    @Environment(\.controlActiveState) private var activeState

    private var tokenColor: Color { Color(nsColor: VariablePillRenderer.color(resolved: model.isResolved)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let dynamicVariable = model.dynamicVariable {
                Text(dynamicVariable.description)
                    .font(.callout)
                Text("Generated on each use")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.environmentName != nil {
                valueField
                footer
            } else {
                noEnvironment
            }
        }
        .padding(12)
        .frame(width: 300)
        .onHover(perform: onHover)
        .onChange(of: fieldFocused) { _, focused in
            syncFocus()
            if !focused { onApply() }
        }
        .onChange(of: activeState) { _, _ in syncFocus() }
    }

    private func syncFocus() {
        model.isFocused = fieldFocused && activeState == .key
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(model.name)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(tokenColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(tokenColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            Spacer(minLength: 4)

            if model.dynamicVariable != nil {
                Label("Built-in", systemImage: "bolt")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if let env = model.environmentName {
                Label(env, systemImage: "square.stack.3d.up")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    @ViewBuilder
    private var valueField: some View {
        HStack(spacing: 6) {
            Group {
                if model.isSecret && !revealSecret {
                    SecureField(model.isDefined ? "Empty" : "Value", text: $model.value)
                } else {
                    TextField(model.isDefined ? "Empty" : "Value", text: $model.value)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
            .focused($fieldFocused)
            .onSubmit(onCommit)

            if model.isSecret {
                Button {
                    revealSecret.toggle()
                } label: {
                    Image(systemName: revealSecret ? "eye.slash" : "eye")
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(revealSecret ? "Hide value" : "Show value")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.isDefined {
                Text(model.isDirty ? "Saved when you click away · esc Cancel" : "Click the value to edit")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Label("Not defined in this environment", systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !model.isDefined {
                Button("Add", action: onCommit)
                    .controlSize(.small)
                    .liquidGlassButton(prominent: true)
            }
        }
    }

    private var noEnvironment: some View {
        HStack(spacing: 8) {
            Label("No active environment", systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Environments…", action: onOpenEnvironments)
                .controlSize(.small)
                .liquidGlassButton()
        }
    }
}

// MARK: - Controller

/// Owns the single variable hover card: show-on-hover delay, hide when the pointer leaves both the
/// token and the card (unless the user is editing), apply edits on Enter / blur / click-away, revert on Esc.
@MainActor
final class VariablePopoverController: NSObject, NSPopoverDelegate {
    static let shared = VariablePopoverController()

    private var popover: NSPopover?
    private var model: VariablePopoverModel?
    private var actions: VariableActions?
    private weak var anchorView: NSView?
    private var anchorRange: NSRange?
    private var pendingAnchor: (view: NSView, range: NSRange)?
    private var showTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var isOverToken = false
    private var isOverPopover = false
    private var escMonitor: Any?
    private var clickMonitor: Any?
    private var scrollObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?

    var isShown: Bool { popover?.isShown == true }

    func pointerEnteredToken(
        name: String,
        range: NSRange,
        rect: NSRect,
        in view: NSView,
        context: VariableContext,
        actions: VariableActions?
    ) {
        isOverToken = true
        closeTask?.cancel()
        if isShown, anchorView === view, anchorRange == range { return }
        // Don't yank a card the user is typing into.
        if model?.isEditing == true { return }

        showTask?.cancel()
        pendingAnchor = (view, range)
        // A short delay only so that sweeping the pointer across a line doesn't flash cards.
        let delay: Duration = isShown ? .milliseconds(50) : .milliseconds(120)
        showTask = Task { [weak self, weak view] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let view, view.window != nil else { return }
            self.show(name: name, range: range, rect: rect, in: view, context: context, actions: actions)
        }
    }

    func pointerLeftToken(in view: NSView) {
        guard anchorView === view || pendingAnchor?.view === view else { return }
        isOverToken = false
        showTask?.cancel()
        pendingAnchor = nil
        scheduleCloseCheck()
    }

    /// The anchor's text changed, scrolled or left the window: token geometry is stale.
    func anchorInvalidated(_ view: NSView) {
        if pendingAnchor?.view === view {
            showTask?.cancel()
            pendingAnchor = nil
        }
        guard anchorView === view else { return }
        close()
    }

    func close() {
        showTask?.cancel()
        closeTask?.cancel()
        popover?.performClose(nil)
    }

    /// A click in the anchor view: the user wants the text, not the card. Drop the card (and any
    /// pending one) at once, so this same click places the caret.
    func dismissForClick(in view: NSView) {
        if pendingAnchor?.view === view {
            showTask?.cancel()
            pendingAnchor = nil
        }
        guard popover != nil else { return }
        closeImmediately()
    }

    private func closeImmediately() {
        popover?.animates = false
        close()
    }

    // MARK: Private

    private func show(
        name: String,
        range: NSRange,
        rect: NSRect,
        in view: NSView,
        context: VariableContext,
        actions: VariableActions?
    ) {
        pendingAnchor = nil
        if let old = popover {
            // Replace immediately (applying any edit) instead of animating out.
            old.animates = false
            old.close()
        }

        let model = VariablePopoverModel(name: name, context: context)
        let content = VariablePopoverView(
            model: model,
            onCommit: { [weak self] in self?.commitAndClose() },
            // Bound to this card's model: a blur can arrive while a replacement card is already shown.
            onApply: { [weak self, weak model] in
                guard let self, let model else { return }
                self.apply(model, actions: actions)
            },
            onOpenEnvironments: { [weak self] in
                self?.close()
                self?.actions?.openEnvironments()
            },
            onHover: { [weak self] hovering in
                guard let self else { return }
                self.isOverPopover = hovering
                if hovering { self.closeTask?.cancel() } else { self.scheduleCloseCheck() }
            }
        )

        let popover = NSPopover()
        // Not `.transient`: that swallows the click that dismisses it, so clicking into the text
        // under the card took two clicks. Outside clicks are handled by `clickMonitor` instead.
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: content)

        self.popover = popover
        self.model = model
        self.actions = actions
        anchorView = view
        anchorRange = range
        isOverPopover = false

        // Hovering must never steal keyboard focus from the field the user is typing in.
        let previousKeyWindow = NSApp.keyWindow
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        if let previousKeyWindow, NSApp.keyWindow !== previousKeyWindow {
            previousKeyWindow.makeKey()
        }
        // SwiftUI focuses the first field on show; drop it so the value isn't pre-selected.
        DispatchQueue.main.async { [weak popover] in
            popover?.contentViewController?.view.window?.makeFirstResponder(nil)
        }

        installMonitors(for: view)
    }

    private func scheduleCloseCheck() {
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self else { return }
            if !self.isOverToken && !self.isOverPopover && self.model?.isEditing != true {
                self.close()
            }
        }
    }

    private func commitAndClose() {
        applyEditIfNeeded(force: true)
        close()
    }

    /// `force`: explicit Enter / Add / Save — also adds an undefined variable with an empty value.
    private func applyEditIfNeeded(force: Bool = false) {
        guard let model else { return }
        apply(model, actions: actions, force: force)
    }

    private func apply(_ model: VariablePopoverModel, actions: VariableActions?, force: Bool = false) {
        guard !model.isCancelled, model.environmentName != nil, model.dynamicVariable == nil else { return }
        guard model.isDirty || (force && !model.isDefined && !model.didCommit) else { return }
        actions?.setValue(model.name, model.value)
        model.markCommitted()
    }

    private func installMonitors(for view: NSView) {
        removeMonitors()
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {  // Esc: revert instead of applying on close
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.popover?.contentViewController?.view.window,
                          event.window === window else { return false }
                    self.model?.isCancelled = true
                    self.close()
                    return true
                }
                if handled { return nil }
            }
            return event
        }
        // Any click outside the card closes it (applying the edit) and still reaches its target.
        clickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let popover = self.popover,
                      event.window !== popover.contentViewController?.view.window else { return }
                self.closeImmediately()
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeImmediately() }
        }
        if let clipView = view.enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view else { return }
                    self.anchorInvalidated(view)
                }
            }
        }
    }

    private func removeMonitors() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
            self.escMonitor = nil
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    // MARK: NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover else { return }
        if closed === popover {
            // Click-away applies the edit (like leaving a field); Esc reverts.
            applyEditIfNeeded()
            removeMonitors()
            popover = nil
            model = nil
            actions = nil
            anchorView = nil
            anchorRange = nil
            isOverPopover = false
        }
        closed.contentViewController = nil
    }
}

// MARK: - Hover tracking for text views

/// Plugs `{{variable}}` hover cards into an `NSTextView` subclass. The view forwards
/// `updateTrackingAreas`, `mouseMoved`, `mouseExited` and invalidation events to it.
@MainActor
final class VariableHoverTracker {
    private weak var textView: NSTextView?
    private var trackingArea: NSTrackingArea?
    /// The token under the pointer; its pill is drawn with a stronger border.
    private(set) var hoveredRange: NSRange? {
        didSet {
            guard hoveredRange != oldValue else { return }
            redrawPill(oldValue)
            redrawPill(hoveredRange)
        }
    }

    /// Set by a click on a token: no card for it until the pointer leaves the token, so editing
    /// the name isn't interrupted by the card popping back up.
    private var suppressed = false

    var isEnabled = false {
        didSet { if !isEnabled { reset() } }
    }
    var context = VariableContext()
    var actions: VariableActions?

    init(textView: NSTextView) {
        self.textView = textView
    }

    func updateTrackingAreas() {
        guard let textView else { return }
        if let trackingArea { textView.removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: textView,
            userInfo: nil
        )
        textView.addTrackingArea(area)
        trackingArea = area
    }

    func mouseMoved(_ event: NSEvent) {
        guard isEnabled, let textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        if let hit = token(at: point, in: textView) {
            guard hoveredRange != hit.range else { return }
            hoveredRange = hit.range
            guard !suppressed else { return }
            VariablePopoverController.shared.pointerEnteredToken(
                name: hit.name, range: hit.range, rect: hit.rect,
                in: textView, context: context, actions: actions
            )
        } else {
            suppressed = false
            guard hoveredRange != nil else { return }
            hoveredRange = nil
            VariablePopoverController.shared.pointerLeftToken(in: textView)
        }
    }

    /// Call before `super.mouseDown`: a click means "edit here", so the card goes away at once.
    func mouseDown(_ event: NSEvent) {
        guard isEnabled, let textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        if token(at: point, in: textView) != nil { suppressed = true }
        VariablePopoverController.shared.dismissForClick(in: textView)
    }

    func mouseExited() {
        suppressed = false
        guard hoveredRange != nil, let textView else { return }
        hoveredRange = nil
        VariablePopoverController.shared.pointerLeftToken(in: textView)
    }

    /// Text changed or the view left its window: drop the card anchored to it.
    func invalidate() {
        hoveredRange = nil
        if let textView { VariablePopoverController.shared.anchorInvalidated(textView) }
    }

    private func reset() {
        if hoveredRange != nil { invalidate() }
    }

    private func redrawPill(_ range: NSRange?) {
        guard let range, let textView, let length = textView.textStorage?.length,
              NSMaxRange(range) <= length else { return }
        let pad = VariablePillRenderer.horizontalPadding + 1
        for rect in VariableTokenGeometry.rects(for: range, in: textView) {
            textView.setNeedsDisplay(rect.insetBy(dx: -pad, dy: -1))
        }
    }

    private func token(at point: NSPoint, in textView: NSTextView) -> (name: String, range: NSRange, rect: NSRect)? {
        guard let storage = textView.textStorage, storage.length > 0 else { return nil }
        let full = NSRange(location: 0, length: storage.length)
        let index = textView.characterIndexForInsertion(at: point)
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            var tokenRange = NSRange()
            guard let name = storage.attribute(.variableToken, at: candidate, longestEffectiveRange: &tokenRange, in: full) as? String else {
                continue
            }
            let rects = VariableTokenGeometry.rects(for: tokenRange, in: textView)
            let pad = VariablePillRenderer.horizontalPadding
            if let rect = rects.first(where: { $0.insetBy(dx: -pad, dy: 0).contains(point) }) {
                return (name, tokenRange, rect.insetBy(dx: -pad, dy: 0))
            }
        }
        return nil
    }
}
