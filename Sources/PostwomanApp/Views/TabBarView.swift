import SwiftUI
import AppKit
import PostwomanCore

struct TabBarView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(appState.tabs) { tab in
                            TabItemView(
                                tab: tab,
                                isActive: tab.id == appState.activeTabID,
                                isLoading: appState.loadingTabIDs.contains(tab.id),
                                onSelect: { appState.selectTab(tab.id) },
                                onClose: { appState.closeTab(tab.id) }
                            )
                            // Ideal width only: never stretched or squeezed by the tabs around it.
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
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
            .padding(.trailing, 8)
        }
        .background(.bar)
    }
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
            Text(tab.request.method.rawValue)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(tab.request.method.badgeColor)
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
