import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PostwomanCore

enum ResponseSubTab: String, CaseIterable, Identifiable {
    case pretty = "Pretty"
    case raw = "Raw"
    case headers = "Headers"
    case preview = "Preview"

    var id: String { rawValue }
}

struct ResponsePaneView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: ResponseSubTab = .pretty
    @State private var headerFilter: String = ""

    var body: some View {
        VStack(spacing: 0) {
            if let response = appState.activeResponse {
                responseHeaderBar(response)
                Divider()
                responseContent(response)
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
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private func responseHeaderBar(_ response: HTTPResponse) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                statusAndMetrics(response)
                Spacer(minLength: 8)
                responseTabButtons(response)
                Divider().frame(height: 16)
                responseActionButtons(response)
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        statusAndMetrics(response)
                    }
                    Spacer(minLength: 4)
                    responseActionButtons(response)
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
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func responseActionButtons(_ response: HTTPResponse) -> some View {
        LiquidGlassGroup(spacing: 6) {
        HStack(spacing: 6) {
            Button {
                let text = rendering(response).prettyText
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                appState.showToast("Copied response")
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
                saveResponseToFile(response)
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

    @ViewBuilder
    private func responseContent(_ response: HTTPResponse) -> some View {
        if let err = response.errorMessage {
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
                let prettyText = rendering(response).prettyText
                if prettyText.isEmpty {
                    emptyBodyView
                } else {
                    CodeTextEditor(
                        text: .constant(prettyText),
                        isEditable: false,
                        highlightJSON: rendering(response).contentType == .json
                    )
                }

            case .raw:
                let raw = rendering(response).rawText
                if raw.isEmpty {
                    emptyBodyView
                } else {
                    CodeTextEditor(
                        text: .constant(raw),
                        isEditable: false,
                        highlightJSON: false
                    )
                }

            case .headers:
                headersTable(response.headers)

            case .preview:
                previewView(response)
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
            headerFilter.isEmpty ||
                $0.key.localizedCaseInsensitiveContains(headerFilter) ||
                $0.value.localizedCaseInsensitiveContains(headerFilter)
        }

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter headers…", text: $headerFilter)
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
    private func previewView(_ response: HTTPResponse) -> some View {
        if rendering(response).contentType == .image, let nsImage = NSImage(data: response.bodyData) {
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let text = rendering(response).prettyText
            if text.isEmpty {
                emptyBodyView
            } else {
                CodeTextEditor(
                    text: .constant(text),
                    isEditable: false,
                    highlightJSON: rendering(response).contentType == .json
                )
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(size: 38))
                .foregroundStyle(.tertiary)
            Text("Ready to Send")
                .font(.title3.weight(.medium))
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

    /// Cached, precomputed text for the active response (see `ResponseRendering`).
    private func rendering(_ response: HTTPResponse) -> ResponseRendering {
        appState.activeRendering ?? ResponseRendering(response)
    }

    private func saveResponseToFile(_ response: HTTPResponse) {
        let panel = NSSavePanel()
        if rendering(response).contentType == .json {
            panel.nameFieldStringValue = "response.json"
            panel.allowedContentTypes = [.json]
        } else {
            panel.nameFieldStringValue = "response.txt"
        }
        if panel.runModal() == .OK, let url = panel.url {
            try? response.bodyData.write(to: url, options: .atomic)
            appState.showToast("Saved response to \(url.lastPathComponent)")
        }
    }
}

private struct ShortcutHintRow: View {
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
