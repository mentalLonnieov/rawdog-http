import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PostwomanCore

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

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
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
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Search + quick action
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
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator.opacity(0.5)))

                if appState.sidebarTab == .collections {
                    Button {
                        newCollectionName = ""
                        showNewCollectionAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.callout)
                            .padding(4)
                    }
                    .buttonStyle(.borderless)
                    .hoverHighlight(cornerRadius: 6)
                    .help("New Collection")
                } else if !appState.history.isEmpty {
                    Button {
                        appState.clearHistory()
                    } label: {
                        Image(systemName: "trash")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(4)
                    }
                    .buttonStyle(.borderless)
                    .hoverHighlight(cornerRadius: 6, isDestructive: true)
                    .help("Clear History")
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider()

            if appState.sidebarTab == .collections {
                collectionsList
            } else {
                historyList
            }
        }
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
                        appState.showImportSheet = true
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(appState.collections) { collection in
                    CollectionSectionView(
                        collection: collection,
                        searchQuery: query,
                        onNewRequest: { folderID in
                            appState.createNewRequest(inCollectionID: collection.id, folderID: folderID)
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
            .listStyle(.sidebar)
        }
    }

    @ViewBuilder
    private var historyList: some View {
        let query = appState.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = appState.history.filter { entry in
            if query.isEmpty { return true }
            return entry.request.displayTitle.lowercased().contains(query) ||
                entry.request.url.lowercased().contains(query) ||
                entry.request.method.rawValue.lowercased().contains(query)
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
            List {
                ForEach(filtered) { entry in
                    Button {
                        appState.openHistoryEntry(entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                MethodBadge(method: entry.request.method, compact: true)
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
            .listStyle(.sidebar)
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
    let onNewRequest: (UUID?) -> Void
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
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(collection.folders) { folder in
                    FolderRowView(
                        folder: folder,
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
                        folderID: nil,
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

                    Menu {
                        Button("New Request") { onNewRequest(nil) }
                        Button("New Folder") { onNewFolder(nil) }
                        Divider()
                        Button("Export Collection…") { onExportCollection() }
                        Button("Rename Collection") { onRenameCollection() }
                        Divider()
                        Button("Delete Collection", role: .destructive) { onDeleteCollection() }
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
                    .opacity(isHoveringHeader ? 1 : 0.35)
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
                .contextMenu {
                    Button("New Request") { onNewRequest(nil) }
                    Button("New Folder") { onNewFolder(nil) }
                    Divider()
                    Button("Export Collection…") { onExportCollection() }
                    Button("Rename Collection") { onRenameCollection() }
                    Divider()
                    Button("Delete Collection", role: .destructive) { onDeleteCollection() }
                }
            }
        }
    }

    private func matches(_ req: APIRequest) -> Bool {
        if searchQuery.isEmpty { return true }
        return req.name.lowercased().contains(searchQuery) ||
            req.url.lowercased().contains(searchQuery) ||
            req.method.rawValue.lowercased().contains(searchQuery)
    }

    private func folderHasMatches(_ folder: RequestFolder) -> Bool {
        folder.requests.contains { matches($0) } || folder.folders.contains { folderHasMatches($0) }
    }
}

private struct FolderRowView: View {
    let folder: RequestFolder
    let searchQuery: String
    let onNewRequest: (UUID?) -> Void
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
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(folder.folders) { sub in
                    FolderRowView(
                        folder: sub,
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
                        folderID: folder.id,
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
                .contextMenu {
                    Button("New Request") { onNewRequest(folder.id) }
                    Button("New Subfolder") { onNewFolder(folder.id) }
                    Divider()
                    Button("Delete Folder", role: .destructive) { onDeleteFolder(folder.id) }
                }
            }
        }
    }

    private func matches(_ req: APIRequest) -> Bool {
        if searchQuery.isEmpty { return true }
        return req.name.lowercased().contains(searchQuery) ||
            req.url.lowercased().contains(searchQuery) ||
            req.method.rawValue.lowercased().contains(searchQuery)
    }

    private func folderHasMatches(_ folder: RequestFolder) -> Bool {
        folder.requests.contains { matches($0) } || folder.folders.contains { folderHasMatches($0) }
    }
}

private struct SavedRequestRowView: View {
    @Environment(AppState.self) private var appState
    let request: APIRequest
    let folderID: UUID?
    let onRename: () -> Void
    let onDuplicate: () -> Void

    private var isSelected: Bool {
        appState.activeTab?.savedRequestID == request.id
    }

    var body: some View {
        Button {
            appState.openSavedRequest(request)
        } label: {
            HStack(spacing: 7) {
                MethodBadge(method: request.method, compact: true)
                Text(request.displayTitle)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 5, isSelected: isSelected)
        .contextMenu {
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
}

struct MethodBadge: View {
    let method: HTTPMethod
    var compact: Bool = false

    var body: some View {
        Text(compact && method == .delete ? "DEL" : (compact && method == .options ? "OPT" : method.rawValue))
            .font(.system(size: compact ? 9.5 : 11, weight: .bold, design: .monospaced))
            .foregroundStyle(method.badgeColor)
            .frame(minWidth: compact ? 30 : 48, alignment: .leading)
    }
}
