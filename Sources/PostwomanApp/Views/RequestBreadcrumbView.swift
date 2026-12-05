import SwiftUI
import AppKit
import PostwomanCore

/// Postman-style header above the URL bar: where the request is saved (collection › folders) and
/// its name, which can be edited in place.
struct RequestBreadcrumbView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let tab = appState.activeTab {
            RequestBreadcrumbContent(tab: tab, path: appState.locationPath(ofTab: tab))
                // A fresh editor per tab, so a half-typed name is never applied to another tab.
                .id(tab.id)
        }
    }
}

private struct RequestBreadcrumbContent: View {
    @Environment(AppState.self) private var appState
    let tab: RequestTabState
    let path: [String]

    @State private var isEditing = false
    @State private var draft = ""
    @State private var isHovering = false
    /// Watches clicks while renaming: SwiftUI keeps a text field focused when you click empty space.
    @State private var outsideClickMonitor: Any?
    @FocusState private var isFieldFocused: Bool

    private static let height: CGFloat = 24
    /// How far the hover and edit boxes reach past the name, without moving the name itself.
    private static let boxInset: CGFloat = 5
    private static let nameFont = Font.system(size: 13, weight: .semibold)
    private static let measuringFont = NSFont.systemFont(ofSize: 13, weight: .semibold)

    private static func fieldWidth(for text: String) -> CGFloat {
        let measured = (text as NSString).size(withAttributes: [.font: measuringFont]).width
        return min(max(ceil(measured) + 24, 140), 480)
    }

    private var name: String {
        let trimmed = tab.request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Request" : trimmed
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tab.request.method.badgeColor)
                .frame(width: 18)

            ForEach(Array(path.enumerated()), id: \.offset) { _, segment in
                Text(segment)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(segment)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }

            nameView
                .layoutPriority(1) // the folders give up width before the name does

            Spacer(minLength: 0)
        }
        .frame(height: Self.height)
        // Switching tabs mid-edit keeps the typed name, like clicking elsewhere does.
        .onDisappear { commit() }
    }

    @ViewBuilder
    private var nameView: some View {
        if isEditing {
            TextField("Request name", text: $draft)
                .textFieldStyle(.plain)
                .font(Self.nameFont)
                .focused($isFieldFocused)
                // Grows with the text instead of taking the whole row, so the path stays readable.
                .frame(maxWidth: Self.fieldWidth(for: draft), minHeight: Self.height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                        .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1)
                        .padding(.horizontal, -Self.boxInset)
                )
                .padding(.trailing, Self.boxInset)
                .onSubmit(commit)
                .onExitCommand(perform: cancel)
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { commit() }
                }
                .onAppear {
                    DispatchQueue.main.async { isFieldFocused = true }
                    startWatchingOutsideClicks()
                }
                .onDisappear(perform: stopWatchingOutsideClicks)
        } else {
            Text(name)
                .font(Self.nameFont)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: Self.height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? Color.primary.opacity(0.07) : .clear)
                        .padding(.horizontal, -Self.boxInset)
                )
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .onTapGesture(perform: startEditing)
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .pointerCursor(.iBeam)
                .help("Rename Request")
        }
    }

    private func startEditing() {
        draft = name
        isEditing = true
    }

    private func commit() {
        guard isEditing else { return }
        isEditing = false
        appState.renameRequest(inTab: tab.id, to: draft) // ignores an empty or unchanged name
    }

    private func cancel() {
        isEditing = false
    }

    /// Ends the rename on a click anywhere but the field, like clicking away in Finder or Postman.
    private func startWatchingOutsideClicks() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            let window = event.window
            // While the field is focused, the window's field editor works on its behalf.
            let field = (window?.firstResponder as? NSTextView)?.delegate as? NSTextField
            let hit = window?.contentView?.superview?.hitTest(event.locationInWindow)
            if let field, let hit, hit.isDescendant(of: field) { return event }

            commit() // removes the field, which ends editing and drops the caret
            return event // the click still goes on to whatever was under it
        }
    }

    private func stopWatchingOutsideClicks() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }
}
