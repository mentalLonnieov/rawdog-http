import SwiftUI
import RawdogCore

struct MainWindowView: View {
    @Environment(AppState.self) private var appState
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
                                RequestPaneView()
                                    .frame(minHeight: 200)
                                ResponsePaneView()
                                    .frame(minHeight: 180)
                            }
                        } else {
                            HSplitView {
                                RequestPaneView()
                                    .frame(minWidth: 340)
                                ResponsePaneView()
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
        .sheet(isPresented: $state.showSaveSheet) {
            SaveRequestSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.showEnvironmentsSheet) {
            EnvironmentsSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.showImportSheet) {
            ImportSheet()
                .environment(appState)
        }
        .sheet(isPresented: $state.showQuickSwitcher) {
            QuickSwitcherSheet()
                .environment(appState)
        }
        .sheet(item: $state.scriptsSheetTarget) { owner in
            ScriptsSheet(owner: owner)
                .environment(appState)
        }
    }
}
