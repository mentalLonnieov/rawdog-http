import SwiftUI
import AppKit
import UniformTypeIdentifiers
import RawdogCore

enum ResponseSubTab: String, CaseIterable, Identifiable {
    case pretty = "Pretty"
    case raw = "Raw"
    case headers = "Headers"
    case tests = "Tests"
    case preview = "Preview"

    var id: String { rawValue }
}

private extension CodeTextEditor.Syntax {
    static func response(_ contentType: ResponseContentType) -> Self {
        if contentType == .json { return .json }
        return contentType.isMarkup ? .markup : .plain
    }
}

struct ResponsePaneView: View {
    @Environment(AppState.self) private var appState
    /// Kept across launches, like the request tab.
    @AppStorage("rawdog.response.subTab") private var selectedTab: ResponseSubTab = .pretty
    @Binding var presentation: Presentation

    struct Presentation {
        var headerFilter = ""
        var webSocket = WebSocketResponseView.Presentation()
    }

    var body: some View {
        VStack(spacing: 0) {
            if appState.activeRequest.kind == .webSocket {
                WebSocketResponseView(session: appState.activeWebSocketSession, presentation: $presentation.webSocket)
            } else if let completed = appState.activeResponse {
                responseHeaderBar(completed)
                Divider()
                responseContent(completed)
            } else if appState.isActiveTabLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Sending request…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Cancel") {
                        if let id = appState.activeTabID {
                            appState.cancelRequest(for: id)
                        }
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyState
            }
        }
        .background(Palette.canvas)
    }

    @ViewBuilder
    private func responseHeaderBar(_ completed: CompletedResponse) -> some View {
        let response = completed.response
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                statusAndMetrics(response)
                Spacer(minLength: 8)
                responseTabButtons(response)
                Divider().frame(height: 16)
                responseActionButtons(completed)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        statusAndMetrics(response)
                    }
                    Spacer(minLength: 4)
                    responseActionButtons(completed)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    responseTabButtons(response)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func statusAndMetrics(_ response: HTTPResponse) -> some View {
        HStack(spacing: 10) {
            if response.isError {
                Label("Request Failed", systemImage: "xmark.octagon.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .liquidGlassBadge(tint: .red, cornerRadius: 12)
            } else {
                Text("\(response.statusCode) \(response.statusText)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(response.statusBadgeColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .liquidGlassBadge(tint: response.statusBadgeColor, cornerRadius: 12)
            }

            HStack(spacing: 10) {
                Label(response.formattedDuration, systemImage: "clock")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Label(response.formattedSize, systemImage: "internaldrive")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if appState.isActiveTabLoading {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private func responseTabButtons(_ response: HTTPResponse) -> some View {
        GlassSegmentedBar(items: ResponseSubTab.allCases, selection: $selectedTab) { tab, isSelected in
            HStack(spacing: 4) {
                Text(tab.rawValue)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if tab == .headers && !response.headers.isEmpty {
                    Text("\(response.headers.count)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15))
                        .clipShape(Capsule())
                }
                if tab == .tests, let report = appState.activeScriptReport, let badge = testsBadge(report) {
                    Text(badge.text)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badge.color.opacity(0.15))
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func responseActionButtons(_ completed: CompletedResponse) -> some View {
        LiquidGlassGroup(spacing: 6) {
        HStack(spacing: 6) {
            Button {
                let text = completed.rendering.prettyText
                NSPasteboard.general.clearContents()
                let copied = NSPasteboard.general.setString(text, forType: .string)
                appState.showToast(copied ? "Copied response" : "Couldn't copy the response")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle())
            .pointerCursor(.pointingHand)
            .help("Copy Response Body")

            Button {
                saveResponseToFile(completed)
            } label: {
                Image(systemName: "arrow.down.doc")
                    .font(.caption)
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .liquidGlass(in: Circle())
            .pointerCursor(.pointingHand)
            .help("Save Response to File")
        }
        }
        .fixedSize()
    }

    /// "passed/total" in green or red; "!" when a script failed without any tests.
    private func testsBadge(_ report: ScriptReport) -> (text: String, color: Color)? {
        let counted = report.tests.filter { $0.status != .skipped }
        if !counted.isEmpty {
            let failing = report.failedCount > 0 || !report.errors.isEmpty
            return ("\(report.passedCount)/\(counted.count)", failing ? .red : .green)
        }
        return report.errors.isEmpty ? nil : ("!", .red)
    }

    @ViewBuilder
    private func responseContent(_ completed: CompletedResponse) -> some View {
        let response = completed.response
        let rendering = completed.rendering
        if selectedTab == .tests {
            ScriptTestsView(report: appState.activeScriptReport ?? ScriptReport())
        } else if let err = response.errorMessage {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 32))
                    .foregroundStyle(.red)
                Text("Could Not Complete Request")
                    .font(.headline)
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 420)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch selectedTab {
            case .pretty:
                let prettyText = rendering.prettyText
                if prettyText.isEmpty {
                    emptyBodyView
                } else {
                    CodeTextEditor(
                        text: .constant(prettyText),
                        isEditable: false,
                        syntax: .response(rendering.contentType),
                        showsLineNumbers: true
                    )
                }

            case .raw:
                let raw = rendering.rawText
                if raw.isEmpty {
                    emptyBodyView
                } else {
                    CodeTextEditor(
                        text: .constant(raw),
                        isEditable: false,
                        showsLineNumbers: true
                    )
                }

            case .headers:
                headersTable(response.headers)

            case .tests:
                EmptyView()

            case .preview:
                previewView(completed)
            }
        }
    }

    private var emptyBodyView: some View {
        VStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text("Empty response body")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func headersTable(_ headers: [KeyValuePair]) -> some View {
        let filtered = headers.filter {
            presentation.headerFilter.isEmpty ||
                $0.key.localizedCaseInsensitiveContains(presentation.headerFilter) ||
                $0.value.localizedCaseInsensitiveContains(presentation.headerFilter)
        }

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter headers…", text: $presentation.headerFilter)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.25))

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(filtered) { header in
                        HStack(alignment: .top, spacing: 12) {
                            Text(header.key)
                                .font(.system(.callout, design: .monospaced).weight(.medium))
                                .foregroundStyle(.primary)
                                .frame(minWidth: 110, idealWidth: 150, maxWidth: 185, alignment: .leading)
                                .textSelection(.enabled)

                            Text(header.value)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        Divider().opacity(0.4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func previewView(_ completed: CompletedResponse) -> some View {
        let rendering = completed.rendering
        if rendering.contentType == .image, let nsImage = NSImage(data: completed.response.bodyData) {
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let text = rendering.prettyText
            if text.isEmpty {
                emptyBodyView
            } else {
                CodeTextEditor(
                    text: .constant(text),
                    isEditable: false,
                    syntax: .response(rendering.contentType)
                )
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            RawdogWaiting()
            LiquidGlassGroup(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                ShortcutHintRow(keys: "⌘ ↩", label: "Send request")
                ShortcutHintRow(keys: "⌘ T", label: "New tab")
                ShortcutHintRow(keys: "⌘ S", label: "Save request")
                ShortcutHintRow(keys: "⌘ K", label: "Quick switcher")
                ShortcutHintRow(keys: "⌘ I", label: "Import cURL or Postman")
                ShortcutHintRow(keys: "⌘ E", label: "Environments & variables")
            }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func saveResponseToFile(_ completed: CompletedResponse) {
        let panel = NSSavePanel()
        if completed.rendering.contentType == .json {
            panel.nameFieldStringValue = "response.json"
            panel.allowedContentTypes = [.json]
        } else {
            panel.nameFieldStringValue = "response.txt"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data = completed.response.bodyData
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try data.write(to: url, options: .atomic)
                }.value
                appState.showToast("Saved response to \(url.lastPathComponent)")
            } catch {
                appState.showToast("Couldn't save the response: \(error.localizedDescription)")
            }
        }
    }
}

struct ShortcutHintRow: View {
    let keys: String
    let label: String

    var body: some View {
        HStack(spacing: 10) {
            Text(keys)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .liquidGlassBadge(cornerRadius: 6)
                .frame(width: 58, alignment: .center)
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

/// The Tests tab: script errors first, then each `pm.test` with its result.
private struct ScriptTestsView: View {
    @Environment(AppState.self) private var appState
    let report: ScriptReport
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case passed = "Passed"
        case failed = "Failed"
        case skipped = "Skipped"

        var id: String { rawValue }
    }

    private var visibleTests: [ScriptTestResult] {
        switch filter {
        case .all: return report.tests
        case .passed: return report.tests.filter { $0.status == .passed }
        case .failed: return report.tests.filter { $0.status == .failed }
        case .skipped: return report.tests.filter { $0.status == .skipped }
        }
    }

    var body: some View {
        if report.tests.isEmpty && report.errors.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checklist")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No tests for this request")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Write pm.test(...) in the request's Scripts → Post-response tab.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                if !report.logs.isEmpty {
                    consoleButton
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    GlassSegmentedBar(items: Filter.allCases, selection: $filter) { item, isSelected in
                        Text(title(for: item))
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                    Spacer(minLength: 8)
                    if !report.logs.isEmpty {
                        consoleButton
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.25))

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(report.errors.enumerated()), id: \.offset) { _, error in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "xmark.octagon.fill")
                                    .foregroundStyle(.red)
                                Text(error.description)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.red.opacity(0.06))
                            Divider().opacity(0.4)
                        }

                        ForEach(visibleTests) { test in
                            row(test)
                            Divider().opacity(0.4)
                        }
                    }
                }
            }
        }
    }

    private func title(for item: Filter) -> String {
        let count: Int
        switch item {
        case .all: count = report.tests.count
        case .passed: count = report.passedCount
        case .failed: count = report.failedCount
        case .skipped: count = report.tests.filter { $0.status == .skipped }.count
        }
        return "\(item.rawValue) \(count)"
    }

    private func row(_ test: ScriptTestResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(statusLabel(test.status))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(statusColor(test.status))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(statusColor(test.status).opacity(0.14), in: Capsule())
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(test.name)
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                if let message = test.message {
                    Text(message)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if test.source != "Request" {
                Text(test.source)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var consoleButton: some View {
        Button {
            appState.bottomPanelTab = .console
            appState.isBottomPanelVisible = true
        } label: {
            Label("\(report.logs.count) console message\(report.logs.count == 1 ? "" : "s")", systemImage: "list.bullet.rectangle")
                .font(.system(size: 11.5))
        }
        .buttonStyle(.borderless)
        .pointerCursor(.pointingHand)
        .help("Show the script output in the Console")
    }

    private func statusLabel(_ status: ScriptTestResult.Status) -> String {
        switch status {
        case .passed: return "PASS"
        case .failed: return "FAIL"
        case .skipped: return "SKIP"
        }
    }

    private func statusColor(_ status: ScriptTestResult.Status) -> Color {
        switch status {
        case .passed: return .green
        case .failed: return .red
        case .skipped: return .secondary
        }
    }
}
