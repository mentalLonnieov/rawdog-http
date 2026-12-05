import SwiftUI
import PostwomanCore

struct MainWindowView: View {
    @Environment(AppState.self) private var appState
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("postwoman.bottomPanel.height") private var bottomPanelHeight: Double = 240

    var body: some View {
        @Bindable var state = appState

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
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

                if let toast = appState.toastMessage {
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .liquidGlass(interactive: false, in: Capsule())
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: appState.toastMessage)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // Environment Picker
                Menu {
                    Button {
                        appState.selectEnvironment(nil)
                    } label: {
                        HStack {
                            Text("No Environment")
                            if appState.activeEnvironmentID == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if !appState.environments.isEmpty {
                        Divider()
                        ForEach(appState.environments) { env in
                            Button {
                                appState.selectEnvironment(env.id)
                            } label: {
                                HStack {
                                    Text(env.name)
                                    if appState.activeEnvironmentID == env.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    Divider()
                    Button("Manage Environments… (⌘E)") {
                        appState.showEnvironmentsSheet = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "globe")
                            .font(.caption)
                        Text(appState.activeEnvironment?.name ?? "No Environment")
                            .font(.callout)
                    }
                }
                .pointerCursor(.pointingHand)
                .help("Select Active Environment")

                Button {
                    appState.showEnvironmentsSheet = true
                } label: {
                    Image(systemName: "slider.vertical.3")
                }
                .pointerCursor(.pointingHand)
                .help("Manage Environments (⌘E)")

                Button {
                    appState.showImportSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.down.on.square")
                }
                .pointerCursor(.pointingHand)
                .help("Import cURL or Postman JSON (⌘I)")

                Button {
                    appState.toggleBottomPanel(appState.bottomPanelTab)
                } label: {
                    Image(systemName: "rectangle.bottomthird.inset.filled")
                }
                .pointerCursor(.pointingHand)
                .help("Console & Terminal (⌥⌘C / ⌃`)")

                Button {
                    appState.toggleLayout()
                } label: {
                    Image(systemName: appState.isVerticalSplit ? "rectangle.split.1x2" : "rectangle.split.2x1")
                }
                .pointerCursor(.pointingHand)
                .help("Toggle Horizontal / Vertical Split (⌘\\)")

                Button {
                    appState.cycleTheme()
                } label: {
                    Image(systemName: appState.themePreference.iconName)
                }
                .pointerCursor(.pointingHand)
                .help("Theme: \(appState.themePreference.rawValue)")
            }
        }
        .environment(\.variableContext, VariableContext(environment: appState.activeEnvironment))
        .environment(\.variableActions, appState.variableActions)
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
    }
}
