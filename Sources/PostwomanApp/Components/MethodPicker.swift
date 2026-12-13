import SwiftUI
import PostwomanCore

/// The URL bar's method button. Opens a custom list instead of the system menu, so every method
/// keeps its colour and the list can be driven from the keyboard. The last entry turns the request
/// into a WebSocket connection.
struct MethodPicker: View {
    @Binding var method: HTTPMethod
    @Binding var kind: RequestKind
    var height: CGFloat = 32
    @State private var isOpen = false

    private var current: MethodPickerItem {
        kind == .webSocket ? .webSocket : .method(method)
    }

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(current.label)
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(current.color)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 92, minHeight: height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .liquidGlass(tint: current.color.opacity(0.12), in: Capsule())
        .pointerCursor(.pointingHand)
        .animation(.snappy(duration: 0.2), value: isOpen)
        .help(kind == .webSocket ? "WebSocket request — pick a method to make it HTTP" : "HTTP Method")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            MethodPickerList(selected: current) { picked in
                switch picked {
                case .method(let picked):
                    kind = .http
                    method = picked
                case .webSocket:
                    kind = .webSocket
                }
                isOpen = false
            }
        }
    }
}

enum MethodPickerItem: Hashable {
    case method(HTTPMethod)
    case webSocket

    static let all: [MethodPickerItem] = HTTPMethod.allCases.map { .method($0) } + [.webSocket]

    var label: String {
        switch self {
        case .method(let method): return method.rawValue
        case .webSocket: return "WS"
        }
    }

    var color: Color {
        switch self {
        case .method(let method): return method.badgeColor
        case .webSocket: return RequestKind.webSocketColor
        }
    }

    var summary: String {
        switch self {
        case .method(let method):
            switch method {
            case .get: return "Read"
            case .post: return "Create"
            case .put: return "Replace"
            case .patch: return "Update"
            case .delete: return "Remove"
            case .head: return "Headers only"
            case .options: return "Capabilities"
            }
        case .webSocket:
            return "WebSocket connection"
        }
    }

    /// Letter that type-to-select jumps by (W for WebSocket).
    var initial: Character? {
        switch self {
        case .method(let method): return method.rawValue.first
        case .webSocket: return "W"
        }
    }
}

private struct MethodPickerList: View {
    let selected: MethodPickerItem
    let onPick: (MethodPickerItem) -> Void

    @State private var highlighted: MethodPickerItem
    @FocusState private var isFocused: Bool

    init(selected: MethodPickerItem, onPick: @escaping (MethodPickerItem) -> Void) {
        self.selected = selected
        self.onPick = onPick
        _highlighted = State(initialValue: selected)
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(MethodPickerItem.all, id: \.self) { item in
                if item == .webSocket {
                    Divider()
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                }
                MethodRow(
                    item: item,
                    isSelected: item == selected,
                    isHighlighted: item == highlighted
                )
                .onHover { if $0 { highlighted = item } }
                .onTapGesture { onPick(item) }
            }
        }
        .padding(6)
        .frame(width: 236)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(.upArrow) { moveHighlight(by: -1); return .handled }
        .onKeyPress(.downArrow) { moveHighlight(by: 1); return .handled }
        .onKeyPress(.return) { onPick(highlighted); return .handled }
        .onKeyPress(characters: .letters) { press in
            jump(to: press.characters) ? .handled : .ignored
        }
    }

    private func moveHighlight(by step: Int) {
        let all = MethodPickerItem.all
        guard let index = all.firstIndex(of: highlighted) else { return }
        highlighted = all[(index + step + all.count) % all.count]
    }

    /// Type-to-select: a letter jumps to the next item starting with it (P cycles POST, PUT, PATCH).
    private func jump(to characters: String) -> Bool {
        guard let letter = characters.uppercased().first else { return false }
        let matches = MethodPickerItem.all.filter { $0.initial == letter }
        guard !matches.isEmpty else { return false }
        if let current = matches.firstIndex(of: highlighted) {
            highlighted = matches[(current + 1) % matches.count]
        } else {
            highlighted = matches[0]
        }
        return true
    }
}

private struct MethodRow: View {
    let item: MethodPickerItem
    let isSelected: Bool
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(item.color)
                .frame(width: 6, height: 6)
            Text(item.label)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(item.color)
                .frame(width: 56, alignment: .leading) // fits OPTIONS, so the hints line up
            Text(item.summary)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .opacity(isSelected ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHighlighted ? item.color.opacity(0.16) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.1), value: isHighlighted)
        .pointerCursor(.pointingHand)
    }
}
