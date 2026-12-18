import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RawdogCore

struct SidebarView: View {
    @Environment(AppState.self) private var appState
    @State private var showNewCollectionAlert = false
    @State private var newCollectionName = ""
    @State private var renameCollectionTarget: RequestCollection?
    @State private var renameRequestTarget: APIRequest?
    @State private var newFolderTargetCollectionID: UUID?
    @State private var newFolderParentID: UUID?
    @State private var newFolderName = ""
    @State private var renameText = ""
    @State private var dragController = SidebarDragController()

    private static let searchBarHeight: CGFloat = 28
    /// The list scrolls beneath the bars floating over it, and its scroll view reaches up under the
    /// window's toolbar (`toolbarHeight`). Below that sits the switcher (`topBarHeight`); the search
    /// bar takes the last `bottomBarHeight` points.
    @State private var toolbarHeight: CGFloat = 0
    @State private var topBarHeight: CGFloat = 0
    @State private var bottomBarHeight: CGFloat = 0
    /// From the scroll view's top edge down to the end of the switcher: where the rows start.
    private var topInset: CGFloat { toolbarHeight + topBarHeight }
    /// How far the fade reaches past the bars: about the list's own padding, so rows at rest stay crisp.
    private static let fadeOverhang: CGFloat = 8

    /// Opaque in the middle, clear at the sidebar's top and bottom edges: rows fade out as they
    /// scroll beneath the bars, and are hidden under the window's toolbar.
    private var edgeFade: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: toolbarHeight)
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: topBarHeight + Self.fadeOverhang)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: bottomBarHeight + Self.fadeOverhang)
        }
    }

    /// Filter + quick action at the bottom of the sidebar, glass like the URL bar.
    private var searchBar: some View {
        @Bindable var state = appState
        return LiquidGlassGroup(spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        appState.sidebarTab == .collections ? "Filter requests…" : "Filter history…",
                        text: $state.sidebarSearch
                    )
                    .textFieldStyle(.plain)
                    .font(.callout)
                    if !appState.sidebarSearch.isEmpty {
                        Button {
                            appState.sidebarSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .hoverHighlight(cornerRadius: 8)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: Self.searchBarHeight)
                .liquidGlass(interactive: false, in: Capsule())

                if appState.sidebarTab == .collections {
                    Button {
                        newCollectionName = ""
                        showNewCollectionAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 12))
                            .frame(width: Self.searchBarHeight, height: Self.searchBarHeight)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .liquidGlass(in: Circle())
                    .pointerCursor(.pointingHand)
                    .help("New Collection")
                } else if !appState.history.isEmpty {
                    Button {
                        appState.clearHistory()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .frame(width: Self.searchBarHeight, height: Self.searchBarHeight)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .liquidGlass(tint: Color.red.opacity(0.12), in: Circle())
                    .pointerCursor(.pointingHand)
                    .help("Clear History")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    var body: some View {
        @Bindable var state = appState

        // The list fills the sidebar and scrolls beneath the bars, fading out under them like
        // Xcode's navigator.
        Group {
            if appState.sidebarTab == .collections {
                collectionsList
            } else {
                historyList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Up to the window's top edge, so the scroll view takes no inset of its own for the toolbar:
        // it counted that one twice. The lists pad their own content to clear the bars instead of
        // using content margins: those moved the clip view, which cut the rows off above the search
        // bar and made hovering pick a row a couple below the pointer.
        .ignoresSafeArea(.container, edges: .top)
        // The mask spans the scroll view's whole frame, under the toolbar too.
        .mask { edgeFade.ignoresSafeArea() }
        .overlay(alignment: .top) {
            // Collections / History switcher, the same glass bar as the request and response tabs
            GlassSegmentedBar(items: SidebarTab.allCases, selection: $state.sidebarTab, fillsWidth: true) { tab, isSelected in
                HStack(spacing: 5) {
                    Image(systemName: tab.iconName)
                        .font(.system(size: 11))
                    Text(tab.rawValue)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
        }
        .overlay(alignment: .bottom) {
            searchBar
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
        }
        .background(Palette.sidebar)
        .background(WindowToolbarHeightReader(height: $toolbarHeight))
        .environment(dragController)
        .alert("New Collection", isPresented: $showNewCollectionAlert) {
            TextField("Collection Name", text: $newCollectionName)
            Button("Create") {
                appState.createCollection(name: newCollectionName)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Folder", isPresented: Binding(
            get: { newFolderTargetCollectionID != nil },
            set: { if !$0 { newFolderTargetCollectionID = nil; newFolderParentID = nil } }
        )) {
            TextField("Folder Name", text: $newFolderName)
            Button("Create") {
                if let cid = newFolderTargetCollectionID {
                    appState.createFolder(name: newFolderName, inCollectionID: cid, parentFolderID: newFolderParentID)
                }
                newFolderTargetCollectionID = nil
                newFolderParentID = nil
            }
            Button("Cancel", role: .cancel) {
                newFolderTargetCollectionID = nil
                newFolderParentID = nil
            }
        }
        .alert("Rename Collection", isPresented: Binding(
            get: { renameCollectionTarget != nil },
            set: { if !$0 { renameCollectionTarget = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let col = renameCollectionTarget {
                    appState.renameCollection(id: col.id, newName: renameText)
                }
                renameCollectionTarget = nil
            }
            Button("Cancel", role: .cancel) { renameCollectionTarget = nil }
        }
        .alert("Rename Request", isPresented: Binding(
            get: { renameRequestTarget != nil },
            set: { if !$0 { renameRequestTarget = nil } }
        )) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let req = renameRequestTarget {
                    appState.renameSavedRequest(id: req.id, newName: renameText)
                }
                renameRequestTarget = nil
            }
            Button("Cancel", role: .cancel) { renameRequestTarget = nil }
        }
    }

    @ViewBuilder
    private var collectionsList: some View {
        let query = appState.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if appState.collections.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                Text("No Collections")
                    .font(.headline)
                Text("Create a collection or import from Postman / cURL.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    Button("New Collection") {
                        newCollectionName = ""
                        showNewCollectionAlert = true
                    }
                    .liquidGlassButton(prominent: true)
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                    Button("Import") {
                        appState.presentedSheet = .importRequest
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // A ScrollView, not a List: the List's outline view kept mouse drags to itself, so rows
            // couldn't be dragged to reorder them.
            ScrollView {
                // Not lazy: each child is a whole collection, so a lazy stack guessed the height of
                // collections off screen from the ones on screen, and the scroll bar's knob changed
                // length as you scrolled. A collection on screen is built whole either way.
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(appState.collections) { collection in
                        CollectionSectionView(
                            collection: collection,
                            searchQuery: query,
                            onNewRequest: { folderID, kind in
                                appState.createNewRequest(inCollectionID: collection.id, folderID: folderID, kind: kind)
                            },
                            onNewFolder: { parentFolderID in
                                newFolderName = ""
                                newFolderTargetCollectionID = collection.id
                                newFolderParentID = parentFolderID
                            },
                            onRenameCollection: {
                                renameText = collection.name
                                renameCollectionTarget = collection
                            },
                            onExportCollection: {
                                exportCollection(collection)
                            },
                            onDeleteCollection: {
                                appState.deleteCollection(id: collection.id)
                            },
                            onDeleteFolder: { folderID in
                                appState.deleteFolder(id: folderID, inCollectionID: collection.id)
                            },
                            onRenameRequest: { req in
                                renameText = req.name
                                renameRequestTarget = req
                            },
                            onDuplicateRequest: { req, folderID in
                                appState.duplicateSavedRequest(req, inCollectionID: collection.id, folderID: folderID)
                            }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .padding(.top, topInset)
                .padding(.bottom, bottomBarHeight)
                // Inside the scroll content: an overlay on the sidebar drew under the scroll view.
                .overlay { SidebarDragPreviewLayer() }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    dragController.bounds = CGRect(origin: .zero, size: size)
                }
                .coordinateSpace(name: SidebarDragController.space)
            }
        }
    }

    @ViewBuilder
    private var historyList: some View {
        let query = appState.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = appState.history.filter { entry in
            if query.isEmpty { return true }
            return entry.request.displayTitle.lowercased().contains(query) ||
                entry.request.url.lowercased().contains(query) ||
                entry.request.badgeText.lowercased().contains(query)
        }

        if filtered.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "clock")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(appState.history.isEmpty ? "No History Yet" : "No Matching History")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // A ScrollView, not a List: a List ignored the content margins that keep its first rows
            // clear of the bars floating over it.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(filtered) { entry in
                        Button {
                            appState.openHistoryEntry(entry)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    MethodBadge(request: entry.request, compact: true)
                                    Text(entry.request.url.isEmpty ? entry.request.displayTitle : entry.request.url)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                HStack(spacing: 6) {
                                    if let code = entry.statusCode {
                                        Text("\(code)")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(statusCodeColor(code))
                                    } else if entry.errorMessage != nil {
                                        Text("ERR")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.red)
                                    }
                                    if let ms = entry.durationMs {
                                        Text(ms < 1000 ? "\(Int(ms)) ms" : String(format: "%.2f s", ms / 1000))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(entry.timestamp, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .hoverHighlight(cornerRadius: 6)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .padding(.top, topInset)
                .padding(.bottom, bottomBarHeight)
            }
        }
    }
    private func exportCollection(_ collection: RequestCollection) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = PostmanExporter.suggestedFilename(for: collection)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try appState.exportCollection(collection, to: url)
            } catch {
                appState.showToast("Export failed: \(error.localizedDescription)")
            }
        }
    }
}

private struct CollectionSectionView: View {
    @Environment(AppState.self) private var appState
    let collection: RequestCollection
    let searchQuery: String
    let onNewRequest: (UUID?, RequestKind) -> Void
    let onNewFolder: (UUID?) -> Void
    let onRenameCollection: () -> Void
    let onExportCollection: () -> Void
    let onDeleteCollection: () -> Void
    let onDeleteFolder: (UUID) -> Void
    let onRenameRequest: (APIRequest) -> Void
    let onDuplicateRequest: (APIRequest, UUID?) -> Void

    @State private var isExpanded = true
    @State private var isHoveringFolder = false
    @State private var isHoveringHeader = false

    var body: some View {
        let filteredRequests = collection.requests.filter { matches($0) }
        let hasVisibleContent = searchQuery.isEmpty ||
            !filteredRequests.isEmpty ||
            collection.folders.contains { folderHasMatches($0) }

        if hasVisibleContent {
            TreeDisclosure(isExpanded: $isExpanded, depth: 0) {
                ForEach(collection.folders) { folder in
                    FolderRowView(
                        folder: folder,
                        collectionID: collection.id,
                        depth: 1,
                        searchQuery: searchQuery,
                        onNewRequest: onNewRequest,
                        onNewFolder: onNewFolder,
                        onDeleteFolder: onDeleteFolder,
                        onRenameRequest: onRenameRequest,
                        onDuplicateRequest: onDuplicateRequest
                    )
                }

                ForEach(filteredRequests) { request in
                    SavedRequestRowView(
                        request: request,
                        collectionID: collection.id,
                        folderID: nil,
                        depth: 1,
                        onRename: { onRenameRequest(request) },
                        onDuplicate: { onDuplicateRequest(request, nil) }
                    )
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(collection.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Spacer()

                    RowActionsMenu(isRowHovered: isHoveringHeader) { menuItems }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isHoveringHeader ? Color.primary.opacity(0.06) : Color.clear)
                )
                .contentShape(Rectangle())
                .onHover { isHoveringHeader = $0 }
                .animation(.easeOut(duration: 0.12), value: isHoveringHeader)
                .pointerCursor(.pointingHand)
                .sidebarDragAndDrop(item: nil, collectionID: collection.id, role: .collection)
                .contextMenu { menuItems }
            }
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("New Request") { onNewRequest(nil, .http) }
        Button("New WebSocket Request") { onNewRequest(nil, .webSocket) }
        Button("New Folder") { onNewFolder(nil) }
        Divider()
        Button("Edit Scripts…") { appState.presentedSheet = .scripts(.collection(collection.id)) }
        Button("Export Collection…") { onExportCollection() }
        Button("Rename Collection") { onRenameCollection() }
        Divider()
        Button("Delete Collection", role: .destructive) { onDeleteCollection() }
    }

    private func matches(_ req: APIRequest) -> Bool {
        if searchQuery.isEmpty { return true }
        return req.name.lowercased().contains(searchQuery) ||
            req.url.lowercased().contains(searchQuery) ||
            req.badgeText.lowercased().contains(searchQuery)
    }

    private func folderHasMatches(_ folder: RequestFolder) -> Bool {
        folder.requests.contains { matches($0) } || folder.folders.contains { folderHasMatches($0) }
    }
}

private struct FolderRowView: View {
    @Environment(AppState.self) private var appState
    let folder: RequestFolder
    let collectionID: UUID
    let depth: Int
    let searchQuery: String
    let onNewRequest: (UUID?, RequestKind) -> Void
    let onNewFolder: (UUID?) -> Void
    let onDeleteFolder: (UUID) -> Void
    let onRenameRequest: (APIRequest) -> Void
    let onDuplicateRequest: (APIRequest, UUID?) -> Void

    @State private var isExpanded = true
    @State private var isHoveringFolder = false

    var body: some View {
        let filteredRequests = folder.requests.filter { matches($0) }
        let hasVisible = searchQuery.isEmpty ||
            !filteredRequests.isEmpty ||
            folder.folders.contains { folderHasMatches($0) }

        if hasVisible {
            TreeDisclosure(isExpanded: $isExpanded, depth: depth) {
                ForEach(folder.folders) { sub in
                    FolderRowView(
                        folder: sub,
                        collectionID: collectionID,
                        depth: depth + 1,
                        searchQuery: searchQuery,
                        onNewRequest: onNewRequest,
                        onNewFolder: onNewFolder,
                        onDeleteFolder: onDeleteFolder,
                        onRenameRequest: onRenameRequest,
                        onDuplicateRequest: onDuplicateRequest
                    )
                }

                ForEach(filteredRequests) { req in
                    SavedRequestRowView(
                        request: req,
                        collectionID: collectionID,
                        folderID: folder.id,
                        depth: depth + 1,
                        onRename: { onRenameRequest(req) },
                        onDuplicate: { onDuplicateRequest(req, folder.id) }
                    )
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(folder.name)
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    RowActionsMenu(isRowHovered: isHoveringFolder) { menuItems }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isHoveringFolder ? Color.primary.opacity(0.06) : Color.clear)
                )
                .contentShape(Rectangle())
                .onHover { isHoveringFolder = $0 }
                .animation(.easeOut(duration: 0.12), value: isHoveringFolder)
                .pointerCursor(.pointingHand)
                .sidebarDragAndDrop(
                    item: .folder(folder.id),
                    collectionID: collectionID,
                    role: .folder(allowsBelow: !isExpanded || (folder.folders.isEmpty && folder.requests.isEmpty)),
                    preview: SidebarDragPreview(title: folder.name, method: nil)
                )
                .contextMenu { menuItems }
            }
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("New Request") { onNewRequest(folder.id, .http) }
        Button("New WebSocket Request") { onNewRequest(folder.id, .webSocket) }
        Button("New Subfolder") { onNewFolder(folder.id) }
        Divider()
        Button("Edit Scripts…") {
            appState.presentedSheet = .scripts(.folder(collectionID: collectionID, folderID: folder.id))
        }
        Divider()
        Button("Delete Folder", role: .destructive) { onDeleteFolder(folder.id) }
    }

    private func matches(_ req: APIRequest) -> Bool {
        if searchQuery.isEmpty { return true }
        return req.name.lowercased().contains(searchQuery) ||
            req.url.lowercased().contains(searchQuery) ||
            req.badgeText.lowercased().contains(searchQuery)
    }

    private func folderHasMatches(_ folder: RequestFolder) -> Bool {
        folder.requests.contains { matches($0) } || folder.folders.contains { folderHasMatches($0) }
    }
}

private struct SavedRequestRowView: View {
    @Environment(AppState.self) private var appState
    let request: APIRequest
    let collectionID: UUID
    let folderID: UUID?
    let depth: Int
    let onRename: () -> Void
    let onDuplicate: () -> Void

    @State private var isHovering = false

    private var isSelected: Bool {
        appState.activeTab?.savedRequestID == request.id
    }

    var body: some View {
        // A tap gesture rather than a Button: a Button keeps the mouse, so the row couldn't be dragged.
        HStack(spacing: 7) {
            MethodBadge(request: request, compact: true)
            Text(request.displayTitle)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            RowActionsMenu(isRowHovered: isHovering) { menuItems }
        }
        .padding(.vertical, 2)
        .padding(.leading, 6)
        // Same trailing inset as collection and folder rows, so all the "…" buttons line up.
        .padding(.trailing, 4)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture { appState.openSavedRequest(request) }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { appState.openSavedRequest(request) }
        .hoverHighlight(cornerRadius: 5, isSelected: isSelected)
        .sidebarDragAndDrop(
            item: .request(request.id),
            collectionID: collectionID,
            role: .request,
            preview: SidebarDragPreview(title: request.displayTitle, method: request.method, kind: request.kind)
        )
        // Requests line up with the labels of folders at the same depth, past their chevron.
        .padding(.leading, SidebarTreeMetrics.leafIndent(depth))
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Open in New Tab") {
            appState.newTab(with: request, savedRequestID: request.id, isDirty: false)
        }
        Button("Duplicate") { onDuplicate() }
        Button("Rename") { onRename() }
        Button("Copy as cURL") {
            let curl = CurlConverter.toCurl(request, variables: appState.activeVariables)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(curl, forType: .string)
            appState.showToast("Copied cURL to clipboard")
        }
        Divider()
        Button("Delete", role: .destructive) {
            appState.deleteSavedRequest(id: request.id)
        }
    }
}

/// The "…" button at the end of a sidebar row: the same actions as its right-click menu.
/// Hidden until the row is hovered.
private struct RowActionsMenu<Items: View>: View {
    let isRowHovered: Bool
    @ViewBuilder let items: () -> Items

    /// Set while a menu opened from this row is up: the pointer leaves the row for the menu,
    /// and the button it hangs from would otherwise vanish.
    @State private var isMenuOpen = false

    var body: some View {
        Menu {
            items()
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: 22, height: 16)
                .contentShape(Rectangle())
        }
        // `.button` + `.plain` lets SwiftUI draw the label itself; the borderless
        // AppKit pop-up ignored the foreground style and drew the dots too dim in dark mode.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverHighlight(cornerRadius: 5)
        .opacity(isRowHovered || isMenuOpen ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: isRowHovered || isMenuOpen)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            // Menus open from the row under the pointer, so a hovered row owns the menu that just opened.
            if isRowHovered { isMenuOpen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isMenuOpen = false
        }
        .accessibilityLabel("More Actions")
    }
}

private enum SidebarTreeMetrics {
    static let indentStep: CGFloat = 14
    static let chevronWidth: CGFloat = 14
    static let chevronSpacing: CGFloat = 2

    /// Leading inset of a request at `depth`, aligned with folder labels at that depth.
    static func leafIndent(_ depth: Int) -> CGFloat {
        CGFloat(depth) * indentStep + chevronWidth + chevronSpacing
    }
}

/// A row that expands to show nested rows, drawn by hand because the tree lives in a ScrollView.
/// Clicking the chevron or the label toggles it, like Postman.
private struct TreeDisclosure<Label: View, Content: View>: View {
    @Binding var isExpanded: Bool
    let depth: Int
    @ViewBuilder let content: () -> Content
    @ViewBuilder let label: () -> Label

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: SidebarTreeMetrics.chevronSpacing) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: SidebarTreeMetrics.chevronWidth, height: SidebarTreeMetrics.chevronWidth)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggle)
                label()
                    .onTapGesture(perform: toggle)
            }
            .padding(.leading, CGFloat(depth) * SidebarTreeMetrics.indentStep)

            if isExpanded {
                content()
            }
        }
    }

    private func toggle() {
        withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
    }
}

struct MethodBadge: View {
    let label: String
    let color: Color
    var compact: Bool = false

    init(method: HTTPMethod, compact: Bool = false) {
        self.init(
            label: compact && method == .delete ? "DEL" : (compact && method == .options ? "OPT" : method.rawValue),
            color: method.badgeColor,
            compact: compact
        )
    }

    /// The request's method, or WS for a WebSocket request.
    init(request: APIRequest, compact: Bool = false) {
        if request.kind == .webSocket {
            self.init(label: "WS", color: RequestKind.webSocketColor, compact: compact)
        } else {
            self.init(method: request.method, compact: compact)
        }
    }

    private init(label: String, color: Color, compact: Bool) {
        self.label = label
        self.color = color
        self.compact = compact
    }

    var body: some View {
        Text(label)
            .font(.system(size: compact ? 9.5 : 11, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(minWidth: compact ? 30 : 48, alignment: .leading)
    }
}
