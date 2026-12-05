import SwiftUI
import PostwomanCore

/// Resizable panel under the request/response split with Console and Terminal tabs (like Postman / VS Code).
struct BottomPanelView: View {
    @Environment(AppState.self) private var appState
    @State private var consoleFilter: ConsoleFilter = .all
    @State private var consoleSearch: String = ""

    var body: some View {
        @Bindable var state = appState

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                GlassSegmentedBar(items: BottomPanelTab.allCases, selection: $state.bottomPanelTab) { tab, isSelected in
                    HStack(spacing: 5) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 11))
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        if tab == .console, !appState.console.entries.isEmpty {
                            Text("\(appState.console.entries.count)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.vertical, 2)

                Spacer(minLength: 8)

                switch appState.bottomPanelTab {
                case .console:
                    consoleControls
                case .terminal:
                    terminalControls
                }

                Divider().frame(height: 16)

                Button {
                    appState.isBottomPanelVisible = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .hoverHighlight(cornerRadius: 6)
                .help("Hide Panel")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)

            Divider()

            switch appState.bottomPanelTab {
            case .console:
                ConsoleView(filter: consoleFilter, search: consoleSearch)
            case .terminal:
                TerminalHostView(session: appState.terminal)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var consoleControls: some View {
        Picker("Filter", selection: $consoleFilter) {
            ForEach(ConsoleFilter.allCases) { filter in
                Text(filter.rawValue).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()

        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Filter by URL, method or status", text: $consoleSearch)
                .textFieldStyle(.plain)
                .font(.callout)
                .frame(minWidth: 120, idealWidth: 200, maxWidth: 240)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

        Button {
            appState.console.clear()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 12))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 6)
        .disabled(appState.console.entries.isEmpty)
        .help("Clear Console")
    }

    @ViewBuilder
    private var terminalControls: some View {
        let session = appState.terminal
        if !session.title.isEmpty {
            Text(session.title)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
        if session.view != nil && !session.isRunning {
            Text("Exited")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
        }
        Button {
            session.restart()
            session.focus()
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12))
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 6)
        .help("Restart Shell")
    }
}

/// Drag strip above the panel that resizes it.
struct PanelResizeHandle: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    @State private var startHeight: Double?

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(height: 6)
            .overlay(Divider(), alignment: .center)
            .contentShape(Rectangle())
            .pointerCursor(.resizeUpDown)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = startHeight ?? height
                        if startHeight == nil { startHeight = base }
                        height = min(max(base - value.translation.height, range.lowerBound), range.upperBound)
                    }
                    .onEnded { _ in startHeight = nil }
            )
    }
}
