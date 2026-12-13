import SwiftUI
import AppKit
import PostwomanCore

enum WebSocketResponseTab: String, CaseIterable, Identifiable {
    case messages = "Messages"
    case handshake = "Handshake"

    var id: String { rawValue }
}

/// The response side of a WebSocket tab: connection status, the message log and the handshake.
struct WebSocketResponseView: View {
    let session: WebSocketSession?

    @State private var selectedTab: WebSocketResponseTab = .messages
    @State private var filter = ""
    @State private var expanded: Set<UUID> = []

    var body: some View {
        if let session, session.status != .idle {
            VStack(spacing: 0) {
                headerBar(session)
                Divider()
                switch selectedTab {
                case .messages: messages(session)
                case .handshake: handshake(session)
                }
            }
        } else {
            emptyState
        }
    }

    // MARK: Header

    private func headerBar(_ session: WebSocketSession) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                statusBadge(session.status)
                counters(session)
                Spacer(minLength: 8)
                tabButtons
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    statusBadge(session.status)
                    counters(session)
                }
                tabButtons
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func statusBadge(_ status: WebSocketSession.Status) -> some View {
        let (title, color, icon) = Self.describe(status)
        HStack(spacing: 5) {
            if status == .connecting {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: icon)
            }
            Text(title)
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .liquidGlassBadge(tint: color, cornerRadius: 12)
        .help(Self.detail(status) ?? title)
    }

    private func counters(_ session: WebSocketSession) -> some View {
        HStack(spacing: 10) {
            if case .connected(let since) = session.status {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Label(Self.elapsed(from: since, to: context.date), systemImage: "clock")
                }
            }
            Label("\(session.sentCount)", systemImage: "arrow.up")
                .help("Messages sent")
            Label("\(session.receivedCount)", systemImage: "arrow.down")
                .help("Messages received")
        }
        .font(.system(size: 11.5, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
    }

    private var tabButtons: some View {
        GlassSegmentedBar(items: WebSocketResponseTab.allCases, selection: $selectedTab) { tab, isSelected in
            Text(tab.rawValue)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .fixedSize()
    }

    // MARK: Messages

    @ViewBuilder
    private func messages(_ session: WebSocketSession) -> some View {
        // Newest first, like Postman.
        let entries = session.log.reversed().filter {
            filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter)
        }

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter messages…", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.callout)
                Button {
                    session.clearLog()
                    expanded.removeAll()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.borderless)
                .hoverHighlight(cornerRadius: 5)
                .pointerCursor(.pointingHand)
                .disabled(session.log.isEmpty)
                .help("Clear Messages")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.25))

            Divider()

            if entries.isEmpty {
                Text(session.log.isEmpty ? "No messages yet." : "No messages match the filter.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            WebSocketLogRow(entry: entry, isExpanded: expanded.contains(entry.id)) {
                                if expanded.contains(entry.id) {
                                    expanded.remove(entry.id)
                                } else {
                                    expanded.insert(entry.id)
                                }
                            }
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }
    }

    // MARK: Handshake

    @ViewBuilder
    private func handshake(_ session: WebSocketSession) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let sent = session.sentRequest {
                    section("Request") {
                        Text("GET \(sent.url)")
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        headerRows(sent.headers, empty: "No headers besides the ones URLSession adds for the upgrade.")
                    }
                }
                section("Response") {
                    if let response = session.handshake {
                        Text("\(response.statusCode) \(response.statusText)")
                            .font(.system(.callout, design: .monospaced).weight(.bold))
                            .foregroundStyle(response.statusCode == 101 ? statusCodeColor(200) : statusCodeColor(response.statusCode))
                        if let subprotocol = session.subprotocol {
                            Text("Subprotocol: \(subprotocol)")
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        headerRows(response.headers, empty: "No headers.")
                    } else {
                        Text(session.status == .connecting ? "Waiting for the server…" : "The server did not answer the handshake.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder
    private func headerRows(_ headers: [KeyValuePair], empty: String) -> some View {
        if headers.isEmpty {
            Text(empty)
                .font(.caption)
                .foregroundStyle(.tertiary)
        } else {
            VStack(spacing: 0) {
                ForEach(headers) { header in
                    HStack(alignment: .top, spacing: 12) {
                        Text(header.key)
                            .font(.system(.callout, design: .monospaced).weight(.medium))
                            .frame(minWidth: 110, idealWidth: 170, maxWidth: 210, alignment: .leading)
                        Text(header.value)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, 5)
                    Divider().opacity(0.4)
                }
            }
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 38))
                .foregroundStyle(.tertiary)
            Text("Not Connected")
                .font(.title3.weight(.medium))
            Text("Messages you send and receive will appear here.")
                .font(.callout)
                .foregroundStyle(.secondary)
            LiquidGlassGroup(spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    ShortcutHintRow(keys: "⌘ ↩", label: "Connect, then send the message")
                    ShortcutHintRow(keys: "⌥⌘ T", label: "New WebSocket tab")
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Helpers

    private static func describe(_ status: WebSocketSession.Status) -> (String, Color, String) {
        switch status {
        case .idle: return ("Not Connected", .secondary, "circle")
        case .connecting: return ("Connecting…", .secondary, "circle")
        case .connected: return ("Connected", statusCodeColor(200), "checkmark.circle.fill")
        case .disconnected: return ("Disconnected", .secondary, "minus.circle.fill")
        case .failed: return ("Connection Failed", statusCodeColor(500), "xmark.octagon.fill")
        }
    }

    private static func detail(_ status: WebSocketSession.Status) -> String? {
        switch status {
        case .disconnected(let code, let reason): return "Close code \(code)" + (reason.map { ": \($0)" } ?? "")
        case .failed(let message): return message
        default: return nil
        }
    }

    private static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// One line of the log: direction, a one-line preview and its time. Clicking a message shows it
/// in full, JSON pretty-printed.
private struct WebSocketLogRow: View {
    let entry: WebSocketLogEntry
    let isExpanded: Bool
    let onToggle: () -> Void

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color)
                    .frame(width: 14)
                Text(preview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(entry.isMessage ? .primary : color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let payload = entry.payload {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(payload.byteCount), countStyle: .file))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Text(Self.timeFormatter.string(from: entry.date))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if isExpanded {
                Text(fullText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if entry.isMessage { onToggle() } }
        .pointerCursor(.pointingHand, enabled: entry.isMessage)
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(fullText, forType: .string)
            }
        }
    }

    /// One line: runs of whitespace (newlines, JSON indentation) become one space.
    private var preview: String {
        entry.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private var fullText: String {
        guard entry.isMessage, let pretty = JSONFormatter.prettyPrint(entry.text) else { return entry.text }
        return pretty
    }

    private var icon: String {
        switch entry.kind {
        case .sent: return "arrow.up"
        case .received: return "arrow.down"
        case .info: return "info.circle"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch entry.kind {
        case .sent: return HTTPMethod.put.badgeColor
        case .received: return HTTPMethod.get.badgeColor
        case .info: return .secondary
        case .error: return statusCodeColor(500)
        }
    }
}
