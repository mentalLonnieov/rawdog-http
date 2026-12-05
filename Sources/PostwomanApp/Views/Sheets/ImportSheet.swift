import SwiftUI
import AppKit
import PostwomanCore

struct ImportSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var curlText: String = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Import Request or Collection")
                    .font(.headline)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .liquidGlassButton()
                    .pointerCursor(.pointingHand)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Paste cURL Command")
                    .font(.callout.weight(.semibold))

                CodeTextEditor(
                    text: $curlText,
                    isEditable: true,
                    highlightJSON: false,
                    fontSize: 12
                )
                .frame(height: 170)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

                HStack {
                    Button("Paste from Clipboard") {
                        if let str = NSPasteboard.general.string(forType: .string) {
                            curlText = str
                        }
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)

                    Spacer()

                    Button("Import cURL") {
                        do {
                            try appState.importCurl(curlText)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                    .liquidGlassButton(prominent: true)
                    .disabled(curlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .pointerCursor(.pointingHand, enabled: !curlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Import Postman JSON File")
                    .font(.callout.weight(.semibold))
                Text("Supports Postman Collection v2.0 / v2.1 and Postman Environment JSON exports.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("Import Postman Collection…") {
                        pickJSONFile(isEnvironment: false)
                    }
                    .liquidGlassButton()
                    .pointerCursor(.pointingHand)
                    Button("Import Postman Environment…") {
                        pickJSONFile(isEnvironment: true)
                    }
                    .liquidGlassButton()
                    .pointerCursor(.pointingHand)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func pickJSONFile(isEnvironment: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                if isEnvironment {
                    try appState.importPostmanEnvironment(from: url)
                } else {
                    try appState.importPostmanCollection(from: url)
                }
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
