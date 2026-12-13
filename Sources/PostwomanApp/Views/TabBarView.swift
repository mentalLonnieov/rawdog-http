import SwiftUI
import AppKit
import PostwomanCore

struct TabBarView: View {
    @Environment(AppState.self) private var appState

    /// Measured width of every tab, used to work out where a dragged tab would land.
    @State private var tabWidths: [UUID: CGFloat] = [:]
    /// The tab being dragged. Updated without animation so it sticks to the pointer.
    @State private var drag: TabDrag?
    /// Where the dragged tab would drop. Changed with animation so the neighbours slide aside.
    @State private var dropIndex: Int?
    /// After a drop: how far the dropped tab still is from its new slot, animated to zero.
    @State private var settle: TabSettle?
    @GestureState private var isDragGestureActive = false

    private static let tabSpacing: CGFloat = 4
    private static let stripSpace = "tabStrip"

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassGroup(spacing: Self.tabSpacing) {
                    HStack(spacing: Self.tabSpacing) {
                        ForEach(Array(appState.tabs.enumerated()), id: \.element.id) { index, tab in
                            TabItemView(
                                tab: tab,
                                isActive: tab.id == appState.activeTabID,
                                isLoading: appState.loadingTabIDs.contains(tab.id) || appState.webSocketSessions[tab.id]?.status == .connecting,
                                onSelect: { appState.selectTab(tab.id) },
                                onClose: { appState.closeTab(tab.id) }
                            )
                            // Ideal width only: never stretched or squeezed by the tabs around it.
                            .fixedSize(horizontal: true, vertical: false)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabWidths[tab.id] = $0 }
                            .offset(x: offset(for: tab.id, at: index))
                            .zIndex(drag?.id == tab.id || settle?.id == tab.id ? 1 : 0)
                            .simultaneousGesture(dragGesture(for: tab.id))
                            .id(tab.id)
                        }
                    }
                    .coordinateSpace(name: Self.stripSpace)
                    .onChange(of: appState.tabs.count) {
                        let open = Set(appState.tabs.map(\.id))
                        tabWidths = tabWidths.filter { open.contains($0.key) }
                    }
                    .onChange(of: isDragGestureActive) { _, active in
                        // A cancelled gesture never calls onEnded; settle the tab anyway.
                        if !active { finishDrag() }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
            // Keep the active tab in view: a new tab opens past the right edge when many are open.
            .onChange(of: appState.activeTabID) { _, id in
                guard let id, drag == nil else { return }
                // Wait a pass so a just-opened tab has been laid out.
                DispatchQueue.main.async {
                    withAnimation(.snappy(duration: 0.25)) { scroller.scrollTo(id) }
                }
            }
            .onAppear {
                if let id = appState.activeTabID { scroller.scrollTo(id) }
            }
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 4)

            Button {
                appState.newTab()
                appState.urlFocusTrigger += 1
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle())
            .pointerCursor(.pointingHand)
            .help("New Tab (⌘T)")
            .contextMenu {
                Button("New HTTP Request") {
                    appState.newTab()
                    appState.urlFocusTrigger += 1
                }
                Button("New WebSocket Request") {
                    appState.newWebSocketTab()
                }
            }
            .padding(.trailing, 8)
        }
        .background(Palette.chrome)
    }

    // MARK: - Reordering by drag

    private func dragGesture(for id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.stripSpace))
            .updating($isDragGestureActive) { _, active, _ in active = true }
            .onChanged { value in updateDrag(id, translation: value.translation.width) }
            .onEnded { _ in finishDrag() }
    }

    private func updateDrag(_ id: UUID, translation: CGFloat) {
        if drag?.id != id {
            guard let from = appState.tabs.firstIndex(where: { $0.id == id }) else { return }
            settle = nil
            drag = TabDrag(id: id, fromIndex: from, translation: 0)
            dropIndex = from
            // Like a browser: the tab you pick up becomes the active one.
            if appState.activeTabID != id { appState.selectTab(id) }
        }
        drag?.translation = translation
        let target = currentDropIndex()
        if target != dropIndex {
            withAnimation(.snappy(duration: 0.2)) { dropIndex = target }
        }
    }

    private func finishDrag() {
        guard let drag else { return }
        let target = dropIndex ?? drag.fromIndex
        let droppedAtX = slotMinX(drag.fromIndex) + clampedTranslation(drag)

        // Commit the new order without animation. Every tab keeps its on-screen position: the
        // neighbours were already shifted into their new slots, and the dropped tab gets an offset
        // equal to its distance from its slot.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            appState.moveTab(drag.id, to: target)
            self.drag = nil
            dropIndex = nil
            settle = TabSettle(id: drag.id, offset: droppedAtX - slotMinX(target))
        }
        // Then glide the dropped tab into place.
        DispatchQueue.main.async {
            guard settle?.id == drag.id else { return }
            withAnimation(.snappy(duration: 0.22)) { settle = nil }
        }
    }

    private func offset(for id: UUID, at index: Int) -> CGFloat {
        if let settle, settle.id == id { return settle.offset }
        guard let drag else { return 0 }
        if id == drag.id { return clampedTranslation(drag) }
        guard let dropIndex else { return 0 }
        let shift = width(of: drag.id) + Self.tabSpacing
        if drag.fromIndex < dropIndex, index > drag.fromIndex, index <= dropIndex { return -shift }
        if dropIndex < drag.fromIndex, index >= dropIndex, index < drag.fromIndex { return shift }
        return 0
    }

    /// The index the dragged tab takes: one past every other tab whose centre it has passed.
    private func currentDropIndex() -> Int {
        guard let drag else { return 0 }
        let center = slotMinX(drag.fromIndex) + clampedTranslation(drag) + width(of: drag.id) / 2
        return appState.tabs.indices.filter { index in
            index != drag.fromIndex
                && slotMinX(index) + width(of: appState.tabs[index].id) / 2 < center
        }.count
    }

    /// The drag translation, limited so the tab can't leave the strip.
    private func clampedTranslation(_ drag: TabDrag) -> CGFloat {
        let start = slotMinX(drag.fromIndex)
        let maxX = slotMinX(appState.tabs.count) - Self.tabSpacing - width(of: drag.id)
        return min(max(start + drag.translation, 0), max(maxX, 0)) - start
    }

    /// Left edge of the slot at `index`, measured from the first tab's left edge.
    private func slotMinX(_ index: Int) -> CGFloat {
        appState.tabs.prefix(index).reduce(0) { $0 + width(of: $1.id) + Self.tabSpacing }
    }

    private func width(of id: UUID) -> CGFloat {
        tabWidths[id] ?? 0
    }
}

private struct TabDrag {
    let id: UUID
    let fromIndex: Int
    var translation: CGFloat
}

private struct TabSettle {
    let id: UUID
    var offset: CGFloat
}

private struct TabItemView: View {
    let tab: RequestTabState
    let isActive: Bool
    let isLoading: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var isHovering = false

    var body: some View {
        // Every slot keeps a fixed footprint so hovering, selecting or sending never changes the tab's
        // width — otherwise all tabs to the right would jump.
        HStack(spacing: 6) {
            Text(tab.request.badgeText)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(tab.request.badgeColor)
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 0, height: 0)
                    }
                }

            // An exact width, measured at the medium weight so selecting a tab doesn't widen it.
            // A flexible `maxWidth` frame let the scroll view hand spare width to every title, so
            // a change in one tab (e.g. its method) reshuffled the spacing of all of them.
            Text(tab.request.displayTitle)
                .font(.system(size: 12, weight: isActive ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Self.titleWidth(tab.request.displayTitle), alignment: .leading)

            ZStack {
                if tab.isDirty && !isHovering {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                } else {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.borderless)
                    .hoverHighlight(cornerRadius: 8)
                    .opacity(isHovering || isActive ? 1 : 0.4)
                    .help("Close Tab (⌘W)")
                }
            }
            .frame(width: 16, height: 16)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(!isActive && isHovering ? Color.primary.opacity(0.06) : Color.clear)
        )
        .liquidGlass(interactive: true, isEnabled: isActive, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .animation(.smooth(duration: 0.22), value: isActive)
        .pointerCursor(.pointingHand)
    }

    private static let maxTitleWidth: CGFloat = 160
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    private static func titleWidth(_ title: String) -> CGFloat {
        let measured = (title as NSString).size(withAttributes: [.font: titleFont]).width
        return min(ceil(measured), maxTitleWidth)
    }
}
