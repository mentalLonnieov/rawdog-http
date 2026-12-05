import SwiftUI
import PostwomanCore

struct QuickSwitcherSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let saved = appState.allSavedRequests()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredSaved = saved.filter {
            q.isEmpty ||
                $0.request.displayTitle.lowercased().contains(q) ||
                $0.request.url.lowercased().contains(q) ||
                $0.collectionName.lowercased().contains(q)
        }

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Jump to saved request…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isFocused)
                    .onSubmit {
                        if let first = filteredSaved.first {
                            appState.openSavedRequest(first.request)
                            dismiss()
                        }
                    }
                Button("Esc") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
            }
            .padding(14)

            Divider()

            if filteredSaved.isEmpty {
                Text("No matching saved requests")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredSaved, id: \.request.id) { item in
                    Button {
                        appState.openSavedRequest(item.request)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            MethodBadge(method: item.request.method, compact: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.request.displayTitle)
                                    .font(.callout.weight(.medium))
                                Text("\(item.collectionName) • \(item.request.url)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverHighlight(cornerRadius: 6)
                }
            }
        }
        .frame(width: 520, height: 360)
        .onAppear {
            isFocused = true
        }
    }
}
