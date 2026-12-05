import SwiftUI
import PostwomanCore

/// The URL bar's method button. Opens a custom list instead of the system menu, so every method
/// keeps its colour and the list can be driven from the keyboard.
struct MethodPicker: View {
    @Binding var method: HTTPMethod
    var height: CGFloat = 32
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(method.rawValue)
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(method.badgeColor)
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
        .liquidGlass(tint: method.badgeColor.opacity(0.12), in: Capsule())
        .pointerCursor(.pointingHand)
        .animation(.snappy(duration: 0.2), value: isOpen)
        .help("HTTP Method")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            MethodPickerList(selected: method) { picked in
                method = picked
                isOpen = false
            }
        }
    }
}

private struct MethodPickerList: View {
    let selected: HTTPMethod
    let onPick: (HTTPMethod) -> Void

    @State private var highlighted: HTTPMethod
    @FocusState private var isFocused: Bool

    init(selected: HTTPMethod, onPick: @escaping (HTTPMethod) -> Void) {
        self.selected = selected
        self.onPick = onPick
        _highlighted = State(initialValue: selected)
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(HTTPMethod.allCases) { method in
                MethodRow(
                    method: method,
                    isSelected: method == selected,
                    isHighlighted: method == highlighted
                )
                .onHover { if $0 { highlighted = method } }
                .onTapGesture { onPick(method) }
            }
        }
        .padding(6)
        .frame(width: 216)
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
        let all = HTTPMethod.allCases
        guard let index = all.firstIndex(of: highlighted) else { return }
        highlighted = all[(index + step + all.count) % all.count]
    }

    /// Type-to-select: a letter jumps to the next method starting with it (P cycles POST, PUT, PATCH).
    private func jump(to characters: String) -> Bool {
        guard let letter = characters.uppercased().first else { return false }
        let all = HTTPMethod.allCases
        let matches = all.filter { $0.rawValue.first == letter }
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
    let method: HTTPMethod
    let isSelected: Bool
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(method.badgeColor)
                .frame(width: 6, height: 6)
            Text(method.rawValue)
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(method.badgeColor)
                .frame(width: 56, alignment: .leading) // fits OPTIONS, so the hints line up
            Text(method.summary)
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
                .fill(isHighlighted ? method.badgeColor.opacity(0.16) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .animation(.easeOut(duration: 0.1), value: isHighlighted)
        .pointerCursor(.pointingHand)
    }
}

private extension HTTPMethod {
    var summary: String {
        switch self {
        case .get: return "Read"
        case .post: return "Create"
        case .put: return "Replace"
        case .patch: return "Update"
        case .delete: return "Remove"
        case .head: return "Headers only"
        case .options: return "Capabilities"
        }
    }
}
