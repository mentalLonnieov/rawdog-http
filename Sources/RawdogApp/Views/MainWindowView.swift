import SwiftUI
import RawdogCore

enum WorkspaceSheet: Hashable, Identifiable {
    case saveRequest
    case environments
    case importRequest
    case quickSwitcher
    case scripts(ScriptOwner)

    var id: Self { self }
}

struct MainWindowView: View {
    @Environment(AppState.self) private var appState
    // The native split views have different identities. Keep pane preferences and drafts here.
    @State private var requestPresentation = RequestPaneView.Presentation()
    @State private var responsePresentation = ResponsePaneView.Presentation()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("rawdog.bottomPanel.height") private var bottomPanelHeight: Double = 240

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
                .background(TitlebarDividerExtension())
                // Our glass button replaces the system's flat one. Like it, the button sits over the
                // sidebar, and moves next to the window buttons while the sidebar is hidden.
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarItem(placement: .automatic) {
                        SidebarToggleButton(columnVisibility: $columnVisibility)
                    }
                }
        } detail: {
            ZStack(alignment: .bottom) {
                GeometryReader { geo in
                    // Leave the request/response split at least ~260 pt.
                    let maxPanel = max(120, Double(geo.size.height) - 260)
                    VStack(spacing: 0) {
                        TabBarView()
                        Divider()

                        if appState.isVerticalSplit {
                            VSplitView {
                                RequestPaneView(presentation: $requestPresentation)
                                    .frame(minHeight: 200)
                                ResponsePaneView(presentation: $responsePresentation)
                                    .frame(minHeight: 180)
                            }
                        } else {
                            HSplitView {
                                RequestPaneView(presentation: $requestPresentation)
                                    .frame(minWidth: 340)
                                ResponsePaneView(presentation: $responsePresentation)
                                    .frame(minWidth: 320)
                            }
                        }

                        if appState.isBottomPanelVisible {
                            PanelResizeHandle(height: $bottomPanelHeight, range: 120...maxPanel)
                            BottomPanelView()
                                .frame(height: min(max(bottomPanelHeight, 120), maxPanel))
                        }
                    }
                }

                VStack(spacing: 10) {
                    if appState.showsSecretKeyReminder {
                        SecretKeyReminder()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let toast = appState.toastMessage {
                        Text(toast)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .liquidGlass(interactive: false, in: Capsule())
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.bottom, 18)
            }
            .animation(.easeInOut(duration: 0.2), value: appState.toastMessage)
            .animation(.easeInOut(duration: 0.2), value: appState.showsSecretKeyReminder)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                MainToolbarControls()
            }
        }
        .environment(\.variableContext, VariableContext(environment: appState.activeEnvironment))
        .environment(\.variableActions, appState.variableActions)
        .toolbarBackground(Palette.chrome, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .preferredColorScheme(appState.themePreference.colorScheme)
        .sheet(item: $state.presentedSheet) { sheet in
            sheetContent(sheet)
                .environment(appState)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: WorkspaceSheet) -> some View {
        switch sheet {
        case .saveRequest: SaveRequestSheet()
        case .environments: EnvironmentsSheet()
        case .importRequest: ImportSheet()
        case .quickSwitcher: QuickSwitcherSheet()
        case .scripts(let owner): ScriptsSheet(owner: owner)
        }
    }
}
