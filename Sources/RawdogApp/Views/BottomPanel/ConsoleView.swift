import SwiftUI
import AppKit
import RawdogCore

/// Postman-style network console: one row per sent request, expandable to everything that went
/// over the wire.
struct ConsoleView: View {
    @Environment(AppState.self) private var appState
    let filter: ConsoleFilter
    let search: String
    @State private var expanded: Set<UUID> = []

    private var visibleEntries: [ConsoleEntry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return appState.console.entries.filter { entry in
            if filter == .errors && !entry.isFailure { return false }
            guard !query.isEmpty else { return true }
            return entry.url.localizedCaseInsensitiveContains(query)
                || entry.method.localizedCaseInsensitiveContains(query)
                || String(entry.response.statusCode).hasPrefix(query)
                || (entry.response.errorMessage?.localizedCaseInsensitiveContains(query) ?? false)
                || entry.scripts.logs.contains { $0.message.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let entries = visibleEntries
        Group {
            if entries.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(entries) { entry in
                                ConsoleEntryRow(
                                    entry: entry,
                                    isExpanded: Binding(
                                        get: { expanded.contains(entry.id) },
                                        set: { isOn in
                                            if isOn { expanded.insert(entry.id) } else { expanded.remove(entry.id) }
                                        }
                                    )
                                )
                                .id(entry.id)
                                Divider().opacity(0.4)
                            }
                        }
                    }
                    .onChange(of: appState.console.entries.last?.id) { _, newID in
                        guard let newID else { return }
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(newID, anchor: .bottom)
                        }
                    }
                    .onAppear {
                        if let last = entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
        .onChange(of: appState.console.entries.first?.id) {
            if !expanded.isEmpty { expanded.formIntersection(appState.console.entries.map(\.id)) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(appState.console.entries.isEmpty ? "Requests you send will appear here." : "No requests match the filter.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ConsoleEntryRow: View {
    @Environment(AppState.self) private var appState
    let entry: ConsoleEntry
    @Binding var isExpanded: Bool

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX") // otherwise a 12-hour system setting turns HH into "h a"
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
            if !entry.scripts.logs.isEmpty || !entry.scripts.errors.isEmpty {
                ConsoleScriptOutput(report: entry.scripts)
                    .padding(.leading, 30)
                    .padding(.trailing, 12)
                    .padding(.bottom, 6)
            }
            if isExpanded {
                ConsoleEntryDetails(entry: entry)
                    .padding(.leading, 28)
                    .padding(.trailing, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(entry.isFailure ? Color.red.opacity(0.05) : Color.clear)
    }

    private var summary: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)

            Text(Self.timeFormatter.string(from: entry.timestamp))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)

            Text(entry.method)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(HTTPMethod(rawValue: entry.method)?.badgeColor ?? .secondary)
                .frame(minWidth: 52, alignment: .leading)

            Text(entry.url)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let error = entry.response.errorMessage {
                Label(error, systemImage: "xmark.octagon.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .frame(maxWidth: 280, alignment: .trailing)
            } else {
                Text("\(entry.response.statusCode) \(entry.response.statusText)")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(entry.response.statusBadgeColor)
                    .lineLimit(1)
            }

            if entry.scripts.tests.contains(where: { $0.status != .skipped }) {
                let counted = entry.scripts.tests.filter { $0.status != .skipped }.count
                Text("Tests \(entry.scripts.passedCount)/\(counted)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(entry.scripts.failedCount > 0 ? .red : .green)
                    .lineLimit(1)
                    .fixedSize()
            }

            Text(entry.response.formattedDuration)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 58, alignment: .trailing)

            Text(entry.response.isError ? "—" : ByteCountFormatter.string(
                fromByteCount: Int64(entry.truncatedResponseBytes ?? entry.response.sizeBytes),
                countStyle: .file
            ))
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(minWidth: 58, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { isExpanded.toggle() }
        .contextMenu { contextMenu }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Copy URL") { copy(entry.url) }
        if let request = entry.request {
            Button("Copy as cURL") { copy(entry.curlCommand(for: request)) }
        }
        if !entry.response.bodyData.isEmpty, let body = entry.response.rawString {
            Button("Copy Response Body") { copy(body) }
        }
        if let request = entry.request {
            Divider()
            Button("Paste cURL into Terminal") {
                appState.pasteIntoTerminal(entry.curlCommand(for: request))
            }
            Button("Open in New Tab") {
                var request = request
                request.id = UUID()
                appState.newTab(with: request, savedRequestID: nil, isDirty: true)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        appState.showToast("Copied to clipboard")
    }
}

/// `console.*` lines and errors from a request's scripts, shown under its console row.
private struct ConsoleScriptOutput: View {
    let report: ScriptReport
    @State private var showsAll = false

    private static let collapsedLimit = 20

    var body: some View {
        let logs = showsAll ? report.logs : Array(report.logs.prefix(Self.collapsedLimit))
        VStack(alignment: .leading, spacing: 2) {
            ForEach(logs) { log in
                line(icon: icon(log.level), color: color(log.level), text: log.message, source: log.source)
            }
            if report.logs.count > logs.count {
                Button("Show \(report.logs.count - logs.count) more") { showsAll = true }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            ForEach(Array(report.errors.enumerated()), id: \.offset) { _, error in
                line(icon: "xmark.octagon.fill", color: .red, text: error.description, source: nil)
            }
        }
    }

    private func line(icon: String, color: Color, text: String, source: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundStyle(color)
                .frame(width: 10)
            Text(text)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let source, source != "Request" {
                Text(source)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private func icon(_ level: ScriptLogEntry.Level) -> String {
        switch level {
        case .log: return "chevron.right"
        case .info: return "info.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private func color(_ level: ScriptLogEntry.Level) -> Color {
        switch level {
        case .log: return .primary
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }
}

/// Expanded part of a console row. Built only when the row is open.
private struct ConsoleEntryDetails: View {
    let entry: ConsoleEntry

    private var response: HTTPResponse { entry.response }
    private var lastHop: NetworkTransaction? { response.transactions.last }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if entry.detailsWereOmitted || entry.request == nil {
                Text(entry.detailsWereOmitted
                    ? "Some details exceeded the Console’s memory limit."
                    : "The request was too large to keep for copying or reopening.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let error = response.errorMessage {
                Text(error)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            if let hop = lastHop {
                let hopNote = response.transactions.count > 1 ? " · final request" : ""
                section("Network" + hopNote) {
                    let rows: [(String, String?)] = [
                        ("Remote Address", hop.remoteAddress.map { address in
                            hop.remotePort.map { "\(address):\($0)" } ?? address
                        }),
                        ("Local Address", hop.localAddress),
                        ("Protocol", hop.networkProtocol),
                        ("TLS", hop.tlsVersion),
                        ("Connection", hop.isReusedConnection ? "Reused" : "New"),
                    ]
                    keyValueRows(rows.compactMap { key, value in value.map { (key, $0) } })
                }
                section("Timings" + hopNote) {
                    TimingBars(timings: hop.timings)
                }
            }

            if response.transactions.count > 1 {
                section("Redirects") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(response.transactions.enumerated()), id: \.offset) { _, hop in
                            HStack(spacing: 8) {
                                Text(hop.statusCode.map(String.init) ?? "—")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(hop.statusCode.map(statusCodeColor) ?? .secondary)
                                    .frame(width: 32, alignment: .leading)
                                Text("\(hop.method) \(hop.url)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }

            if response.sentRequest != nil {
                section("Request Headers", count: entry.requestHeaders.count) {
                    keyValueRows(entry.requestHeaders.map { ($0.key, $0.value) })
                }
            }

            if let body = response.sentRequest?.body, !body.isEmpty {
                section("Request Body") {
                    ConsoleBodyView(data: body, truncatedFrom: entry.truncatedRequestBytes).equatable()
                }
            }

            if !response.isError {
                section("Response Headers", count: response.headers.count) {
                    keyValueRows(response.headers.map { ($0.key, $0.value) })
                }
                if !response.bodyData.isEmpty {
                    section("Response Body") {
                        ConsoleBodyView(data: response.bodyData, truncatedFrom: entry.truncatedResponseBytes).equatable()
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, count: Int? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            content()
        }
    }

    private func keyValueRows(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if rows.isEmpty {
                Text("None")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(width: 230, alignment: .leading)
                    Text(row.1)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .textSelection(.enabled)
            }
        }
    }
}

/// A body in an open console row. Equatable so that re-rendering the row (a new request arriving,
/// typing in the filter field) doesn't pretty-print up to 512 KB again.
private struct ConsoleBodyView: View, Equatable {
    let data: Data
    let truncatedFrom: Int?

    var body: some View {
        let text = JSONFormatter.prettyPrint(data)
            ?? String(data: data, encoding: .utf8)
        VStack(alignment: .leading, spacing: 4) {
            if let text {
                CodeTextEditor(text: .constant(text), isEditable: false, syntax: .json, fontSize: 11.5)
                    .frame(height: min(260, max(44, CGFloat(text.split(separator: "\n", omittingEmptySubsequences: false).count) * 15 + 12)))
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Text("<binary data, \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))>")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let truncatedFrom {
                Text("Showing the first \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(truncatedFrom), countStyle: .file)).")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Waterfall of one hop's phases, scaled to its total time.
private struct TimingBars: View {
    let timings: NetworkTransaction.Timings

    private struct Bar {
        let name: String
        let startMs: Double
        let ms: Double
        let color: Color
    }

    private var bars: [Bar] {
        let phases: [(String, Double?, Color)] = [
            ("DNS Lookup", timings.dnsMs, .teal),
            ("TCP Connect", timings.connectMs, .orange),
            ("TLS Handshake", timings.tlsMs, .purple),
            ("Waiting (TTFB)", timings.waitingMs, .green),
            ("Download", timings.downloadMs, .blue),
        ]
        var offset = 0.0
        return phases.compactMap { name, ms, color in
            guard let ms else { return nil }
            defer { offset += ms }
            return Bar(name: name, startMs: offset, ms: ms, color: color)
        }
    }

    var body: some View {
        let bars = self.bars
        let total = max(timings.totalMs ?? bars.map(\.ms).reduce(0, +), bars.map { $0.startMs + $0.ms }.max() ?? 0, 0.001)

        VStack(alignment: .leading, spacing: 3) {
            ForEach(bars, id: \.name) { bar in
                HStack(spacing: 12) {
                    Text(bar.name)
                        .font(.system(size: 11.5, design: .monospaced))
                        .frame(width: 230, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(bar.color.opacity(0.8))
                            .frame(width: max(2, geo.size.width * bar.ms / total))
                            .offset(x: geo.size.width * min(bar.startMs / total, 1))
                    }
                    .frame(height: 8)
                    .frame(maxWidth: 260)
                    Text(Self.format(bar.ms))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .trailing)
                }
            }
            if let totalMs = timings.totalMs {
                HStack(spacing: 12) {
                    Text("Total")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .frame(width: 230, alignment: .leading)
                    Spacer().frame(maxWidth: 260)
                    Text(Self.format(totalMs))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .frame(width: 70, alignment: .trailing)
                }
            }
        }
    }

    private static func format(_ ms: Double) -> String {
        ms < 1000 ? String(format: "%.1f ms", ms) : String(format: "%.2f s", ms / 1000)
    }
}
