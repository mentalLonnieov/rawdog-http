import SwiftUI
import RawdogCore

/// The window toolbar's controls, in the same glass capsules as the tab strip and the URL bar:
/// the environment picker, then one capsule holding the action buttons.
struct MainToolbarControls: View {
    @Environment(AppState.self) private var appState

    static let height: CGFloat = 30

    var body: some View {
        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                EnvironmentMenu()

                HStack(spacing: 2) {
                    ToolbarIconButton(systemImage: "slider.vertical.3", help: "Manage Environments (⌘E)") {
                        appState.presentedSheet = .environments
                    }
                    ToolbarIconButton(systemImage: "square.and.arrow.down.on.square", help: "Import cURL or Postman JSON (⌘I)") {
                        appState.presentedSheet = .importRequest
                    }
                    ToolbarIconButton(
                        systemImage: "rectangle.bottomthird.inset.filled",
                        help: "Console & Terminal (⌥⌘C / ⌃`)",
                        isOn: appState.isBottomPanelVisible
                    ) {
                        appState.toggleBottomPanel(appState.bottomPanelTab)
                    }
                    ToolbarIconButton(
                        systemImage: appState.isVerticalSplit ? "rectangle.split.1x2" : "rectangle.split.2x1",
                        help: "Toggle Horizontal / Vertical Split (⌘\\)"
                    ) {
                        appState.toggleLayout()
                    }
                    ToolbarIconButton(
                        systemImage: appState.themePreference.iconName,
                        help: "Theme: \(appState.themePreference.rawValue)"
                    ) {
                        appState.cycleTheme()
                    }
                }
                .padding(.horizontal, 3)
                .frame(height: Self.height)
                .liquidGlass(interactive: false, in: Capsule())
            }
        }
    }
}

/// Environment selector: a glass capsule with the active environment, opening the system menu.
private struct EnvironmentMenu: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let active = appState.activeEnvironment

        Menu {
            Button {
                appState.selectEnvironment(nil)
            } label: {
                if appState.activeEnvironmentID == nil {
                    Label("No Environment", systemImage: "checkmark")
                } else {
                    Text("No Environment")
                }
            }

            if !appState.environments.isEmpty {
                Divider()
                ForEach(appState.environments) { env in
                    Button {
                        appState.selectEnvironment(env.id)
                    } label: {
                        if appState.activeEnvironmentID == env.id {
                            Label(env.name, systemImage: "checkmark")
                        } else {
                            Text(env.name)
                        }
                    }
                }
            }

            Divider()
            Button("Manage Environments… (⌘E)") {
                appState.presentedSheet = .environments
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(active == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                Text(active?.name ?? "No Environment")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(active == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 200, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: MainToolbarControls.height)
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .liquidGlass(in: Capsule())
        .pointerCursor(.pointingHand)
        .help("Select Active Environment")
    }
}

/// Shows and hides the sidebar, in a glass capsule like the controls on the right. It stands in
/// for the system's sidebar button, which is drawn flat.
struct SidebarToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    private var isSidebarVisible: Bool { columnVisibility != .detailOnly }

    var body: some View {
        ToolbarIconButton(
            systemImage: "sidebar.left",
            help: isSidebarVisible ? "Hide Sidebar" : "Show Sidebar"
        ) {
            withAnimation {
                columnVisibility = isSidebarVisible ? .detailOnly : .all
            }
        }
        .padding(.horizontal, 3)
        .frame(height: MainToolbarControls.height)
        .liquidGlass(interactive: false, in: Capsule())
    }
}

/// An icon inside the toolbar's glass capsule; highlighted on hover, tinted while `isOn`.
private struct ToolbarIconButton: View {
    let systemImage: String
    let help: String
    var isOn: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .regular))
                .frame(width: 30, height: 24)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 12, isSelected: isOn)
        .help(help)
    }
}
