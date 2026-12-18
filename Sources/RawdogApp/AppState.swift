import Foundation
import AppKit
import SwiftUI
import Observation
import RawdogCore

enum BottomPanelTab: String, CaseIterable, Identifiable {
    case console = "Console"
    case terminal = "Terminal"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .console: return "list.bullet.rectangle"
        case .terminal: return "terminal"
        }
    }
}

/// A collection or folder whose scripts are being edited in the scripts sheet.
enum ScriptOwner: Hashable, Identifiable {
    case collection(UUID)
    case folder(collectionID: UUID, folderID: UUID)

    var id: Self { self }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case collections = "Collections"
    case history = "History"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .collections: return "folder"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

@MainActor
private final class RequestUndoTarget {
    let managers = NSHashTable<UndoManager>.weakObjects()

    func removeActions() {
        for manager in managers.allObjects { manager.removeAllActions(withTarget: self) }
    }
}

/// NotificationCenter supports removing this immutable registration from any thread.
private final class TerminationObservation: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

@Observable
@MainActor
final class AppState {
    // Persistent domain state
    var collections: [RequestCollection] = []
    var environments: [APIEnvironment] = []
    /// Whether the key that encrypts secret values could open all of them.
    var secretKeyStatus: SecretKeyStatus = .ready
    /// Asks the user to save the key: there is one, and it isn't the one they last saved.
    var showsSecretKeyReminder = false
    @ObservationIgnored private var secretKeyFingerprint: String?
    /// "Not Now" hides the reminder until the next launch.
    @ObservationIgnored private var secretKeyReminderSnoozed = false
    private static let savedSecretKeyDefaultsKey = "rawdog.savedSecretKeyFingerprint"
    var history: [HistoryEntry] = []
    var tabs: [RequestTabState] = []
    var activeTabID: UUID?
    var activeEnvironmentID: UUID?
    var isVerticalSplit: Bool = false

    // Transient UI state
    var sidebarTab: SidebarTab = .collections
    var sidebarSearch: String = ""
    private var responsesByTabID: [UUID: CompletedResponse] = [:]
    var loadingTabIDs: Set<UUID> = []
    /// WebSocket connections and their message logs, by tab.
    var webSocketSessions: [UUID: WebSocketSession] = [:]
    /// Tests, console output and errors from the scripts of each tab's last send.
    var scriptReportsByTabID: [UUID: ScriptReport] = [:]
    /// `pm.globals` values. Kept for the session only.
    var scriptGlobals: [String: String] = [:]
    /// `pm.collectionVariables` values by collection. Kept for the session only.
    var collectionVariables: [UUID: [String: String]] = [:]
    var themePreference: ThemePreference = .system
    var toastMessage: String?

    // Bottom panel (console & terminal)
    var isBottomPanelVisible: Bool = false {
        didSet { UserDefaults.standard.set(isBottomPanelVisible, forKey: "rawdog.bottomPanel.visible") }
    }
    var bottomPanelTab: BottomPanelTab = .console {
        didSet { UserDefaults.standard.set(bottomPanelTab.rawValue, forKey: "rawdog.bottomPanel.tab") }
    }
    let console = ConsoleLog()
    let terminal = TerminalSession()

    // Sheets & focus triggers
    var presentedSheet: WorkspaceSheet?
    var urlFocusTrigger: Int = 0
    var responseSearchFocusTrigger: Int = 0

    private let store: PersistenceStore
    private let requestExecution: RequestExecution
    @ObservationIgnored private var inFlightTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var saveWorkspaceTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var terminationObservation: TerminationObservation?
    @ObservationIgnored private var requestUndoTargets: [UUID: RequestUndoTarget] = [:]

    init(
        store: PersistenceStore = PersistenceStore(),
        httpClient: HTTPTransport = HTTPClient()
    ) {
        self.store = store
        self.requestExecution = RequestExecution(client: httpClient)

        let snapshot = store.loadAll()
        self.collections = snapshot.collections
        self.environments = snapshot.environments
        self.secretKeyStatus = store.secretKeyStatus
        refreshSecretKeyState()
        self.history = snapshot.history
        self.tabs = snapshot.workspace.tabs
        self.activeTabID = snapshot.workspace.activeTabID
        self.activeEnvironmentID = snapshot.workspace.activeEnvironmentID
        self.isVerticalSplit = snapshot.workspace.isVerticalSplit

        if let savedTheme = UserDefaults.standard.string(forKey: "rawdog.theme"),
           let pref = ThemePreference(rawValue: savedTheme) {
            self.themePreference = pref
        }
        if let savedTab = UserDefaults.standard.string(forKey: "rawdog.bottomPanel.tab"),
           let tab = BottomPanelTab(rawValue: savedTab) {
            self.bottomPanelTab = tab
        }
        self.isBottomPanelVisible = UserDefaults.standard.bool(forKey: "rawdog.bottomPanel.visible")

        // Make sure a debounced workspace save and queued disk writes are not lost on quit.
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingSaves()
                self?.terminal.terminate()
            }
        }
        terminationObservation = TerminationObservation(token: token)
    }

    deinit {
        for task in inFlightTasks.values { task.cancel() }
        saveWorkspaceTask?.cancel()
        toastTask?.cancel()
    }

    func flushPendingSaves() {
        if saveWorkspaceTask != nil {
            saveWorkspaceTask?.cancel()
            saveWorkspaceTask = nil
            store.saveWorkspace(currentWorkspace())
        }
        store.flush()
    }

    // MARK: - Computed Helpers

    var activeTabIndex: Int? {
        guard let activeTabID else { return nil }
        return tabs.firstIndex(where: { $0.id == activeTabID })
    }

    var activeTab: RequestTabState? {
        guard let idx = activeTabIndex else { return nil }
        return tabs[idx]
    }

    var activeRequest: APIRequest {
        get { activeTab?.request ?? APIRequest() }
        set {
            guard let idx = activeTabIndex else { return }
            if tabs[idx].request.kind == .webSocket, newValue.kind != .webSocket {
                webSocketSessions.removeValue(forKey: tabs[idx].id)?.disconnect()
            }
            tabs[idx].request = newValue
            tabs[idx].request.updatedAt = Date()
            scheduleSaveWorkspace()
        }
    }

    var activeEnvironment: APIEnvironment? {
        guard let id = activeEnvironmentID else { return nil }
        return environments.first(where: { $0.id == id })
    }

    var activeVariables: [String: String] {
        activeEnvironment?.dictionary() ?? [:]
    }

    var activeResponse: CompletedResponse? {
        guard let activeTabID else { return nil }
        return responsesByTabID[activeTabID]
    }

    var activeScriptReport: ScriptReport? {
        guard let activeTabID else { return nil }
        return scriptReportsByTabID[activeTabID]
    }

    var isActiveTabLoading: Bool {
        guard let activeTabID else { return false }
        return loadingTabIDs.contains(activeTabID)
    }

    var activeWebSocketSession: WebSocketSession? {
        guard let activeTabID else { return nil }
        return webSocketSessions[activeTabID]
    }

    /// What ⌘↩ does in the active tab, for the Request menu.
    var primaryActionTitle: String {
        guard activeRequest.kind == .webSocket else {
            return isActiveTabLoading ? "Cancel Request" : "Send Request"
        }
        switch activeWebSocketSession?.status {
        case .connected?: return "Send Message"
        case .connecting?: return "Cancel Connecting"
        default: return "Connect"
        }
    }

    func setTheme(_ pref: ThemePreference) {
        themePreference = pref
        UserDefaults.standard.set(pref.rawValue, forKey: "rawdog.theme")
    }

    func cycleTheme() {
        let all = ThemePreference.allCases
        if let idx = all.firstIndex(of: themePreference) {
            setTheme(all[(idx + 1) % all.count])
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Tab Management

    /// Opens an empty WebSocket request in a new tab with the URL bar focused.
    func newWebSocketTab() {
        newTab(with: APIRequest(kind: .webSocket))
        urlFocusTrigger += 1
    }

    func newTab(with request: APIRequest = APIRequest(), savedRequestID: UUID? = nil, isDirty: Bool = false) {
        let tab = RequestTabState(request: request, savedRequestID: savedRequestID, isDirty: isDirty)
        tabs.append(tab)
        activeTabID = tab.id
        scheduleSaveWorkspace()
    }

    func selectTab(_ id: UUID) {
        activeTabID = id
        scheduleSaveWorkspace()
    }

    /// Moves a tab so it ends up at `destination` in the reordered list.
    func moveTab(_ id: UUID, to destination: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(destination, 0), tabs.count - 1)
        guard target != from else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: target)
        scheduleSaveWorkspace()
    }

    func closeTab(_ id: UUID) {
        cancelRequest(for: id)
        webSocketSessions.removeValue(forKey: id)?.disconnect()
        responsesByTabID.removeValue(forKey: id)
        scriptReportsByTabID.removeValue(forKey: id)
        requestUndoTargets.removeValue(forKey: id)?.removeActions()
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: idx)

        if tabs.isEmpty {
            let fresh = RequestTabState()
            tabs = [fresh]
            activeTabID = fresh.id
        } else if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            activeTabID = tabs[nextIdx].id
        }
        scheduleSaveWorkspace()
    }

    func openSavedRequest(_ request: APIRequest) {
        if let existing = tabs.first(where: { $0.savedRequestID == request.id }) {
            activeTabID = existing.id
            scheduleSaveWorkspace()
            return
        }
        // Replace single empty untouched tab if applicable
        if tabs.count == 1,
           let first = tabs.first,
           first.savedRequestID == nil,
           !first.isDirty,
           first.request.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tabs[0] = RequestTabState(id: first.id, request: request, savedRequestID: request.id, isDirty: false)
            activeTabID = first.id
            scheduleSaveWorkspace()
            return
        }
        newTab(with: request, savedRequestID: request.id, isDirty: false)
    }

    func openHistoryEntry(_ entry: HistoryEntry) {
        var req = entry.request
        req.id = UUID()
        newTab(with: req, savedRequestID: nil, isDirty: true)
    }

    // MARK: - HTTP Execution

    func sendOrCancelActiveRequest() {
        guard let tabID = activeTabID else { return }
        if activeRequest.kind == .http, Self.isWebSocketURL(activeRequest.url) {
            // A ws:// or wss:// URL can only mean a WebSocket.
            activeRequest.kind = .webSocket
        }
        if activeRequest.kind == .webSocket {
            if activeWebSocketSession?.status.isConnected == true {
                sendWebSocketMessage()
            } else {
                toggleWebSocketConnection(for: tabID)
            }
            return
        }
        if loadingTabIDs.contains(tabID) {
            cancelRequest(for: tabID)
        } else {
            sendRequest(for: tabID)
        }
    }

    func sendRequest(for tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = tabs[idx]
        let requestSnapshot = tab.request
        let chain = scriptChain(for: tab)
        let environment = activeEnvironment
        let environmentID = environment?.id
        let initialVariables = ScriptVariables(
            globals: scriptGlobals,
            collection: chain.collectionID.flatMap { collectionVariables[$0] } ?? [:],
            environment: environment?.dictionary() ?? [:]
        )
        let secretNames = Set(
            (environment?.variables ?? [])
                .filter { $0.isEnabled && $0.isSecret }
                .map { $0.key.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
        let info = ScriptRunner.Info(
            requestName: requestSnapshot.displayTitle,
            requestID: (tab.savedRequestID ?? requestSnapshot.id).uuidString,
            environmentName: environment?.name ?? ""
        )

        cancelRequest(for: tabID)
        loadingTabIDs.insert(tabID)

        let task = Task { [weak self, requestExecution] in
            let result = await requestExecution.run(
                requestSnapshot, scripts: chain, variables: initialVariables, secretNames: secretNames, info: info
            ) { [weak self] before, after, phase, report in
                self?.applyScriptVariables(from: before, to: after, collectionID: chain.collectionID,
                                           environmentID: environmentID, phase: phase, report: &report)
            }
            guard let self, let result, !Task.isCancelled else { return }

            let response = result.completed.response
            self.loadingTabIDs.remove(tabID)
            self.inFlightTasks.removeValue(forKey: tabID)
            self.responsesByTabID[tabID] = result.completed
            self.scriptReportsByTabID[tabID] = result.report.isEmpty ? nil : result.report
            self.console.record(request: result.request, variables: result.variables, response: response, scripts: result.report)

            self.recordHistory(HistoryEntry(
                request: requestSnapshot,
                statusCode: response.isError ? nil : response.statusCode,
                durationMs: response.durationMs,
                sizeBytes: response.sizeBytes,
                errorMessage: response.errorMessage
            ))
        }
        inFlightTasks[tabID] = task
    }

    // MARK: - WebSocket

    static func isWebSocketURL(_ url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://")
    }

    /// Connects the tab's WebSocket request, or disconnects it (cancels while connecting).
    func toggleWebSocketConnection(for tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        let session = webSocketSessions[tabID] ?? WebSocketSession()
        webSocketSessions[tabID] = session
        if session.isActive {
            session.disconnect()
            return
        }
        let request = tab.request
        session.onConnectionResult = { [weak self] handshake, error, durationMs in
            self?.recordHistory(HistoryEntry(
                request: request,
                statusCode: error == nil ? handshake?.statusCode ?? 101 : handshake?.statusCode,
                durationMs: durationMs,
                errorMessage: error
            ))
        }
        session.connect(request, variables: activeVariables)
    }

    /// Sends the active tab's composed message over its open connection.
    func sendWebSocketMessage() {
        guard let session = activeWebSocketSession, session.status.isConnected else { return }
        let text = WebSocketRequestBuilder.messageText(activeRequest.webSocket, variables: activeVariables)
        guard !text.isEmpty else {
            showToast("Type a message to send")
            return
        }
        session.send(text)
    }

    private func recordHistory(_ entry: HistoryEntry) {
        history.insert(entry, at: 0)
        if history.count > 200 {
            history = Array(history.prefix(200))
        }
        store.saveHistory(history)
    }

    // MARK: - Scripts

    /// The scripts that run around the tab's request: its collection's, its folders' (outermost
    /// first), then its own. An unsaved request has only its own.
    private func scriptChain(for tab: RequestTabState) -> RequestExecution.Scripts {
        var owners: [(label: String, scripts: RequestScripts)] = []
        var collectionID: UUID?
        if let savedID = tab.savedRequestID {
            for collection in collections {
                guard let folders = collection.folderChain(toRequest: savedID) else { continue }
                collectionID = collection.id
                owners.append(("Collection “\(collection.name)”", collection.scripts))
                owners += folders.map { ("Folder “\($0.name)”", $0.scripts) }
                break
            }
        }
        owners.append(("Request", tab.request.scripts))

        func sources(_ phase: ScriptPhase) -> [ScriptSource] {
            owners.compactMap { owner in
                let code = owner.scripts.code(for: phase)
                return RequestScripts.hasCode(code) ? ScriptSource(label: owner.label, code: code) : nil
            }
        }
        return RequestExecution.Scripts(collectionID: collectionID, preRequest: sources(.preRequest), postResponse: sources(.postResponse))
    }

    /// Applies what a script run changed (not the whole result, so a send running at the same time
    /// or an edit made meanwhile isn't overwritten). Environment changes are saved to disk.
    private func applyScriptVariables(
        from before: ScriptVariables,
        to after: ScriptVariables,
        collectionID: UUID?,
        environmentID: UUID?,
        phase: ScriptPhase,
        report: inout ScriptReport
    ) {
        func apply(_ old: [String: String], _ new: [String: String], to target: inout [String: String]) {
            for (key, value) in new where old[key] != value { target[key] = value }
            for key in old.keys where new[key] == nil { target.removeValue(forKey: key) }
        }
        apply(before.globals, after.globals, to: &scriptGlobals)
        if before.collection != after.collection {
            if let collectionID, collections.contains(where: { $0.id == collectionID }) {
                apply(before.collection, after.collection, to: &collectionVariables[collectionID, default: [:]])
                if collectionVariables[collectionID]?.isEmpty == true {
                    collectionVariables.removeValue(forKey: collectionID)
                }
            } else {
                report.logs.append(ScriptLogEntry(
                    level: .warn,
                    message: "The request isn't saved in a collection, so pm.collectionVariables changes were not kept.",
                    source: "Rawdog HTTP",
                    phase: phase
                ))
            }
        }

        guard before.environment != after.environment else { return }
        guard let environmentID, let envIndex = environments.firstIndex(where: { $0.id == environmentID }) else {
            report.logs.append(ScriptLogEntry(
                level: .warn,
                message: "No environment is selected, so pm.environment changes were not saved.",
                source: "Rawdog HTTP",
                phase: phase
            ))
            return
        }
        var updated = environments
        var variables = updated[envIndex].variables
        for (key, value) in after.environment.sorted(by: { $0.key < $1.key }) where before.environment[key] != value {
            if let index = variables.lastIndex(where: { $0.isEnabled && $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == key }) {
                variables[index].value = value
            } else {
                variables.append(EnvironmentVariable(key: key, value: value))
            }
        }
        for key in before.environment.keys where after.environment[key] == nil {
            variables.removeAll { $0.isEnabled && $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == key }
        }
        guard variables != updated[envIndex].variables else { return }
        updated[envIndex].variables = variables
        saveEnvironments(updated)
    }

    /// Names of the collection and folders whose scripts also run around the tab's request.
    func inheritedScriptOwners(ofTab tab: RequestTabState) -> [String] {
        guard let savedID = tab.savedRequestID else { return [] }
        for collection in collections {
            guard let folders = collection.folderChain(toRequest: savedID) else { continue }
            var names: [String] = []
            if !collection.scripts.isEmpty { names.append("“\(collection.name)”") }
            names += folders.filter { !$0.scripts.isEmpty }.map { "“\($0.name)”" }
            return names
        }
        return []
    }

    /// Scripts of a collection or folder, for the scripts sheet.
    func scripts(of owner: ScriptOwner) -> RequestScripts? {
        switch owner {
        case .collection(let id):
            return collections.first { $0.id == id }?.scripts
        case .folder(let collectionID, let folderID):
            return collections.folder(withID: folderID, in: collectionID)?.scripts
        }
    }

    func title(of owner: ScriptOwner) -> String {
        switch owner {
        case .collection(let id):
            return collections.first { $0.id == id }?.name ?? "Collection"
        case .folder(let collectionID, let folderID):
            return collections.folder(withID: folderID, in: collectionID)?.name ?? "Folder"
        }
    }

    func setScripts(_ scripts: RequestScripts, of owner: ScriptOwner) {
        switch owner {
        case .collection(let id):
            guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
            collections[index].scripts = scripts
        case .folder(let collectionID, let folderID):
            guard collections.updateFolder(withID: folderID, in: collectionID, { $0.scripts = scripts }) else { return }
        }
        store.saveCollections(collections)
    }

    func cancelRequest(for tabID: UUID) {
        inFlightTasks[tabID]?.cancel()
        inFlightTasks.removeValue(forKey: tabID)
        loadingTabIDs.remove(tabID)
    }

    // MARK: - Save & Collections

    func saveActiveRequest() {
        guard let idx = activeTabIndex else { return }
        let tab = tabs[idx]

        if let savedID = tab.savedRequestID {
            var savedRequest = tab.request
            savedRequest.id = savedID
            if collections.updateRequest(withID: savedID, { $0 = savedRequest }) {
                tabs[idx].markSaved()
                store.saveCollections(collections)
                scheduleSaveWorkspace()
                showToast("Saved “\(tab.request.displayTitle)”")
                return
            }
        }
        presentedSheet = .saveRequest
    }

    func saveActiveRequestAs(name: String, collectionID: UUID, folderID: UUID?) -> Bool {
        guard let idx = activeTabIndex else { return false }
        var req = tabs[idx].request
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        req.name = trimmed.isEmpty ? req.displayTitle : trimmed
        req.updatedAt = Date()
        if tabs[idx].savedRequestID != nil {
            // Saving as a new copy gets a new ID
            req.id = UUID()
        }

        guard collections.insertRequest(req, in: collectionID, folderID: folderID) else {
            showToast("That collection is no longer available")
            return false
        }
        tabs[idx].request = req
        tabs[idx].savedRequestID = req.id
        tabs[idx].markSaved()
        store.saveCollections(collections)
        scheduleSaveWorkspace()
        showToast("Saved to collection")
        return true
    }

    func createCollection(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        collections.append(RequestCollection(name: trimmed))
        store.saveCollections(collections)
    }

    func renameCollection(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[idx].name = trimmed
        store.saveCollections(collections)
    }

    func deleteCollection(id: UUID) {
        collections.removeAll(where: { $0.id == id })
        collectionVariables.removeValue(forKey: id)
        store.saveCollections(collections)
        closeTabsOfDeletedRequests()
    }

    func createFolder(name: String, inCollectionID collectionID: UUID, parentFolderID: UUID? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              collections.insertFolder(RequestFolder(name: trimmed), in: collectionID, parentID: parentFolderID) else { return }
        store.saveCollections(collections)
    }

    func createNewRequest(inCollectionID collectionID: UUID, folderID: UUID? = nil, kind: RequestKind = .http) {
        let req = APIRequest(name: kind == .webSocket ? "New WebSocket" : "New Request", kind: kind, method: .get, url: "")
        guard collections.insertRequest(req, in: collectionID, folderID: folderID) else { return }
        store.saveCollections(collections)
        openSavedRequest(req)
        urlFocusTrigger += 1
    }

    func deleteFolder(id: UUID, inCollectionID collectionID: UUID) {
        guard collections.removeFolder(withID: id, in: collectionID) else { return }
        store.saveCollections(collections)
        closeTabsOfDeletedRequests()
    }

    func deleteSavedRequest(id: UUID) {
        collections.removeRequests(withID: id)
        store.saveCollections(collections)
        closeTabsOfDeletedRequests()
    }

    /// Closes the tabs of saved requests that no collection holds any more, like Postman does when
    /// a request, or the folder or collection it was in, is deleted.
    private func closeTabsOfDeletedRequests() {
        var remaining = Set<UUID>()
        func collect(_ requests: [APIRequest], _ folders: [RequestFolder]) {
            remaining.formUnion(requests.map(\.id))
            for folder in folders { collect(folder.requests, folder.folders) }
        }
        for collection in collections { collect(collection.requests, collection.folders) }

        let orphaned = tabs.filter { tab in
            tab.savedRequestID.map { !remaining.contains($0) } ?? false
        }
        for tab in orphaned { closeTab(tab.id) }
    }

    func duplicateSavedRequest(_ request: APIRequest, inCollectionID collectionID: UUID, folderID: UUID? = nil) {
        var copy = request
        copy.id = UUID()
        copy.name = "\(request.name) Copy"
        copy.updatedAt = Date()
        guard collections.insertRequest(copy, in: collectionID, folderID: folderID) else { return }
        store.saveCollections(collections)
        openSavedRequest(copy)
    }

    func renameSavedRequest(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard collections.updateRequest(withID: id, { $0.name = trimmed }) else { return }
        for tIdx in tabs.indices where tabs[tIdx].savedRequestID == id {
            tabs[tIdx].request.name = trimmed
            // The collection already has the new name, so it is not an unsaved edit.
            tabs[tIdx].baseline?.name = trimmed
        }
        store.saveCollections(collections)
        scheduleSaveWorkspace()
    }

    /// Whether `item` can be dropped at `target` (not onto itself, not a folder into itself).
    func canMoveCollectionItem(_ item: CollectionItem, to target: CollectionDropTarget) -> Bool {
        collections.canMove(item, to: target)
    }

    /// Moves a request or folder within or between collections; open tabs keep pointing at it.
    @discardableResult
    func moveCollectionItem(_ item: CollectionItem, to target: CollectionDropTarget) -> Bool {
        let moved = withAnimation(.snappy(duration: 0.25)) { collections.move(item, to: target) }
        guard moved else { return false }
        store.saveCollections(collections)
        return true
    }

    /// Collection and folder names leading to the tab's saved request, outermost first; empty for
    /// a request that isn't saved in a collection.
    func locationPath(ofTab tab: RequestTabState) -> [String] {
        guard let savedID = tab.savedRequestID else { return [] }
        for collection in collections {
            if let folders = collection.folderPath(toRequest: savedID) {
                return [collection.name] + folders
            }
        }
        return []
    }

    /// Renames the request open in a tab. A saved request is renamed in its collection right away
    /// (like renaming it in the sidebar), so the rename alone doesn't leave the tab unsaved.
    func renameRequest(inTab tabID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = tabs.firstIndex(where: { $0.id == tabID }),
              tabs[idx].request.name != trimmed else { return }
        if let savedID = tabs[idx].savedRequestID {
            renameSavedRequest(id: savedID, newName: trimmed)
        } else {
            tabs[idx].request.name = trimmed
            scheduleSaveWorkspace()
        }
    }

    // MARK: - Environments

    func selectEnvironment(_ id: UUID?) {
        activeEnvironmentID = id
        scheduleSaveWorkspace()
    }

    func saveEnvironments(_ updated: [APIEnvironment]) {
        environments = updated
        if let activeID = activeEnvironmentID, !environments.contains(where: { $0.id == activeID }) {
            activeEnvironmentID = environments.first?.id
        }
        store.saveEnvironments(environments)
        scheduleSaveWorkspace()
        // The first secret value makes the key.
        refreshSecretKeyState()
    }

    // MARK: - Secret key

    /// Reads the key's status once queued writes are done, and shows the reminder to save the key
    /// when it is needed.
    func refreshSecretKeyState() {
        Task { [weak self, store] in
            let state = await store.secretKeyState()
            guard let self else { return }
            secretKeyStatus = state.status
            secretKeyFingerprint = state.fingerprint
            updateSecretKeyReminder()
        }
    }

    private func updateSecretKeyReminder() {
        let saved = UserDefaults.standard.string(forKey: Self.savedSecretKeyDefaultsKey)
        // While values are locked, importing the right key comes first; the sheet says so.
        showsSecretKeyReminder = secretKeyStatus == .ready
            && secretKeyFingerprint != nil
            && secretKeyFingerprint != saved
            && !secretKeyReminderSnoozed
    }

    /// Remembers that the user has this key somewhere (a hash of it, not the key).
    private func markSecretKeySaved(_ exportedKey: String) {
        guard let fingerprint = PersistenceStore.secretKeyFingerprint(ofExportedKey: exportedKey) else { return }
        UserDefaults.standard.set(fingerprint, forKey: Self.savedSecretKeyDefaultsKey)
        updateSecretKeyReminder()
    }

    func snoozeSecretKeyReminder() {
        secretKeyReminderSnoozed = true
        showsSecretKeyReminder = false
    }

    /// The key that encrypts secret values, as text; `nil` (with a toast) when it can't be had.
    private func exportSecretKey() -> String? {
        do {
            return try store.exportSecretKey()
        } catch {
            showToast(error.localizedDescription)
            return nil
        }
    }

    /// Copies the key, marked as concealed so clipboard managers leave it out of their history.
    func copySecretKey() {
        guard let key = exportSecretKey() else { return }
        let pasteboard = NSPasteboard.general
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealed], owner: nil)
        pasteboard.setString(key, forType: .string)
        pasteboard.setString("", forType: concealed)
        markSecretKeySaved(key)
        showToast("Copied the key")
    }

    func saveSecretKeyToFile() {
        guard let key = exportSecretKey() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Rawdog HTTP key.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data((key + "\n").utf8).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            markSecretKeySaved(key)
            showToast("Saved the key")
        } catch {
            showToast("Couldn't save the key: \(error.localizedDescription)")
        }
    }

    /// Replaces the key with an exported one and puts the values it unlocked back.
    /// - Returns: the unlocked values by variable id, for editors holding a copy of the environments.
    func importSecretKey(_ text: String) throws -> [UUID: String] {
        let unlocked = try store.importSecretKey(text, environments: environments)
        environments = environments.fillingSecretValues(unlocked)
        // The user had this key already, so there is nothing to remind them of.
        UserDefaults.standard.set(PersistenceStore.secretKeyFingerprint(ofExportedKey: text), forKey: Self.savedSecretKeyDefaultsKey)
        refreshSecretKeyState()
        return unlocked
    }

    /// Starts over with a new key; secret values that were locked are dropped. The new key hasn't been
    /// saved, so the reminder comes back even if it was put off.
    func resetSecretKey() throws {
        try store.resetSecretKey(environments: environments)
        secretKeyReminderSnoozed = false
        refreshSecretKeyState()
    }

    /// Stable action set for the variable hover card (created once so views don't re-render on it).
    @ObservationIgnored lazy var variableActions = VariableActions(
        setValue: { [weak self] name, value in self?.setActiveEnvironmentVariable(name, value: value) },
        openEnvironments: { [weak self] in self?.presentedSheet = .environments }
    )

    /// Sets a variable in the active environment from the inline hover card. Updates the entry that
    /// currently wins resolution (the last enabled one with that key), or appends a new one.
    func setActiveEnvironmentVariable(_ name: String, value: String) {
        guard let activeID = activeEnvironmentID,
              let envIndex = environments.firstIndex(where: { $0.id == activeID }) else { return }
        var updated = environments
        let variables = updated[envIndex].variables
        if let index = variables.lastIndex(where: {
            $0.isEnabled && $0.key.trimmingCharacters(in: .whitespacesAndNewlines) == name
        }) {
            guard updated[envIndex].variables[index].value != value else { return }
            updated[envIndex].variables[index].value = value
        } else {
            updated[envIndex].variables.append(EnvironmentVariable(key: name, value: value))
        }
        saveEnvironments(updated)
    }

    // MARK: - Bottom Panel

    /// Shows the panel on `tab`, or hides it when it is already showing that tab.
    func toggleBottomPanel(_ tab: BottomPanelTab) {
        if isBottomPanelVisible && bottomPanelTab == tab {
            isBottomPanelVisible = false
        } else {
            bottomPanelTab = tab
            isBottomPanelVisible = true
        }
    }

    /// Puts a command at the terminal prompt without running it.
    func pasteIntoTerminal(_ command: String) {
        bottomPanelTab = .terminal
        isBottomPanelVisible = true
        // Paste once the panel has put the terminal view in the window.
        Task { @MainActor [terminal] in
            terminal.paste(command)
        }
    }

    // MARK: - History

    func clearHistory() {
        history.removeAll()
        store.saveHistory(history)
    }

    // MARK: - Import / Export

    func importCurl(_ command: String) throws {
        let req = try CurlConverter.parse(command)
        newTab(with: req, savedRequestID: nil, isDirty: true)
        showToast("Imported cURL request")
    }

    /// Pasting a cURL command into the URL bar fills the active request from it, like Postman.
    /// Returns false when `text` isn't a cURL command, so it is pasted as usual.
    func pasteCurlIntoActiveRequest(_ text: String, undoManager: UndoManager?) -> Bool {
        guard CurlConverter.looksLikeCurlCommand(text), let tabID = activeTabID else { return false }
        do {
            let parsed = try CurlConverter.parse(text)
            let previous = activeRequest
            replaceRequest(inTab: tabID, with: CurlConverter.apply(parsed, onto: previous), undoManager: undoManager)
            undoManager?.setActionName("Paste cURL")
            showToast("Imported cURL request")
        } catch {
            showToast("Couldn't import cURL: \(error.localizedDescription)")
        }
        return true
    }

    private func replaceRequest(inTab tabID: UUID, with request: APIRequest, undoManager: UndoManager?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let previous = tabs[idx].request
        tabs[idx].request = request
        tabs[idx].request.updatedAt = Date()
        scheduleSaveWorkspace()
        guard let undoManager else { return }
        let target = requestUndoTargets[tabID] ?? RequestUndoTarget()
        requestUndoTargets[tabID] = target
        target.managers.add(undoManager)
        undoManager.registerUndo(withTarget: target) { [weak self, weak undoManager] _ in
            MainActor.assumeIsolated {
                self?.replaceRequest(inTab: tabID, with: previous, undoManager: undoManager)
            }
        }
    }

    func importPostmanCollection(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let collection = try PostmanImporter.importCollection(from: data)
        collections.append(collection)
        store.saveCollections(collections)
        showToast("Imported collection “\(collection.name)”")
    }

    func exportCollection(_ collection: RequestCollection, to url: URL) throws {
        let data = try PostmanExporter.exportCollection(collection)
        try data.write(to: url, options: .atomic)
        showToast("Exported “\(collection.name)”")
    }

    func importPostmanEnvironment(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let env = try PostmanImporter.importEnvironment(from: data)
        environments.append(env)
        activeEnvironmentID = env.id
        store.saveEnvironments(environments)
        scheduleSaveWorkspace()
        refreshSecretKeyState()
        showToast("Imported environment “\(env.name)”")
    }

    func toggleLayout() {
        isVerticalSplit.toggle()
        scheduleSaveWorkspace()
    }

    // MARK: - All Saved Requests (for Quick Switcher)

    func allSavedRequests() -> [(collectionName: String, request: APIRequest)] {
        var result: [(String, APIRequest)] = []
        for collection in collections {
            for req in collection.requests {
                result.append((collection.name, req))
            }
            collectRequests(from: collection.folders, prefix: collection.name, into: &result)
        }
        return result
    }

    private func collectRequests(
        from folders: [RequestFolder],
        prefix: String,
        into result: inout [(String, APIRequest)]
    ) {
        for folder in folders {
            let path = "\(prefix) / \(folder.name)"
            for req in folder.requests {
                result.append((path, req))
            }
            collectRequests(from: folder.folders, prefix: path, into: &result)
        }
    }

    // MARK: - Persistence Debouncing

    private func scheduleSaveWorkspace() {
        saveWorkspaceTask?.cancel()
        saveWorkspaceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            store.saveWorkspace(currentWorkspace())
            saveWorkspaceTask = nil
        }
    }

    private func currentWorkspace() -> PersistedWorkspace {
        PersistedWorkspace(
            tabs: tabs,
            activeTabID: activeTabID,
            activeEnvironmentID: activeEnvironmentID,
            isVerticalSplit: isVerticalSplit
        )
    }
}
