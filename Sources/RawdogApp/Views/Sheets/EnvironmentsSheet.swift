import SwiftUI
import AppKit
import RawdogCore

struct EnvironmentsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draftEnvs: [APIEnvironment] = []
    @State private var selectedEnvID: UUID?
    @State private var importError: String?
    @State private var showingKeyImport = false
    @State private var keyImportText = ""
    @State private var showingKeyReset = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Environments & Variables")
                    .font(.headline)
                Spacer()
                secretKeyMenu
                Button("Import Postman Env…") {
                    importPostmanEnv()
                }
                .liquidGlassButton()
                .controlSize(.small)
                .pointerCursor(.pointingHand)
                Button("Done") {
                    appState.saveEnvironments(draftEnvs)
                    dismiss()
                }
                .liquidGlassButton(prominent: true)
                .controlSize(.small)
                .pointerCursor(.pointingHand)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.bottom, 6)
            }

            secretKeyBanner

            Divider()

            HSplitView {
                // Left: Environment List
                VStack(spacing: 0) {
                    List(selection: $selectedEnvID) {
                        ForEach(draftEnvs) { env in
                            HStack {
                                Text(env.name)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(env.variables.filter(\.isEnabled).count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .tag(env.id)
                        }
                    }

                    Divider()

                    HStack(spacing: 8) {
                        Button {
                            let newEnv = APIEnvironment(
                                name: "New Environment",
                                variables: [EnvironmentVariable(key: "base_url", value: "https://", isEnabled: true)]
                            )
                            draftEnvs.append(newEnv)
                            selectedEnvID = newEnv.id
                        } label: {
                            Image(systemName: "plus")
                                .padding(4)
                        }
                        .buttonStyle(.borderless)
                        .hoverHighlight(cornerRadius: 5)
                        .help("Add Environment")

                        Button {
                            guard let id = selectedEnvID else { return }
                            draftEnvs.removeAll { $0.id == id }
                            selectedEnvID = draftEnvs.first?.id
                        } label: {
                            Image(systemName: "minus")
                                .padding(4)
                        }
                        .buttonStyle(.borderless)
                        .disabled(selectedEnvID == nil)
                        .hoverHighlight(cornerRadius: 5, isDestructive: true, enabled: selectedEnvID != nil)
                        .help("Delete Environment")

                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                }
                .frame(minWidth: 190, maxWidth: 230)

                // Right: Selected Environment Editor
                if let idx = draftEnvs.firstIndex(where: { $0.id == selectedEnvID }) {
                    environmentDetail(env: $draftEnvs[idx])
                } else {
                    VStack(spacing: 8) {
                        Text("Select or create an environment")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(width: 720, height: 460)
        .onAppear {
            draftEnvs = appState.environments
            selectedEnvID = appState.activeEnvironmentID ?? draftEnvs.first?.id
        }
        .alert("Import Key", isPresented: $showingKeyImport) {
            SecureField(EnvironmentsSheet.keyPlaceholder, text: $keyImportText)
            Button("Import") {
                importKey(keyImportText)
                keyImportText = ""
            }
            Button("Cancel", role: .cancel) { keyImportText = "" }
        } message: {
            Text("Paste a key exported from Rawdog HTTP. It replaces the key in the Keychain, and secret values are encrypted with it from now on.")
        }
        .confirmationDialog("Reset the key?", isPresented: $showingKeyReset) {
            Button("Reset Key", role: .destructive) {
                do {
                    try appState.resetSecretKey()
                    importError = nil
                    appState.showToast("Made a new key")
                } catch {
                    importError = error.localizedDescription
                }
            }
        } message: {
            Text("Secret values that are locked are deleted. The values you can see stay, encrypted with a new key; a key you exported before no longer opens them.")
        }
    }

    private static let keyPlaceholder = "rawdog-key:v1:…"
    /// The last column holds "Add" in the header and a delete button in each row; one width for both
    /// keeps the columns before it lined up.
    private static let actionColumnWidth: CGFloat = 56

    // MARK: Secret key

    /// Secret values are encrypted in environments.json; only their key is in the Keychain. Exporting
    /// the key lets the data folder be moved to another Mac or restored from a backup.
    private var secretKeyMenu: some View {
        Menu {
            Button("Copy Key") { appState.copySecretKey() }
            Button("Save Key to File…") { appState.saveSecretKeyToFile() }
            Divider()
            Button("Import Key…") { showingKeyImport = true }
            Button("Import Key from File…") { importKeyFromFile() }
            Divider()
            Button("Reset Key…", role: .destructive) { showingKeyReset = true }
        } label: {
            Label("Secret Key", systemImage: "key")
        }
        .menuStyle(.button)
        .fixedSize()
        .controlSize(.small)
        .help("Secret values are encrypted in the data folder; their key is kept in the Keychain")
    }

    @ViewBuilder
    private var secretKeyBanner: some View {
        let message: String? = switch appState.secretKeyStatus {
        case .ready:
            nil
        case .locked(let count):
            "\(Self.secretValues(count)) were encrypted with another key. Import that key to unlock them, or reset the key to delete them."
        case .keychainUnavailable(let count):
            "Rawdog HTTP couldn't read its key from the Keychain, so \(Self.secretValues(count)) can't be decrypted. Allow access when macOS asks after a restart, or import the key."
        }
        if let message {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Import Key…") { showingKeyImport = true }
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
    }

    private static func secretValues(_ count: Int) -> String {
        count == 1 ? "1 secret value" : "\(count) secret values"
    }

    private func importKey(_ text: String) {
        do {
            let unlocked = try appState.importSecretKey(text)
            draftEnvs = draftEnvs.fillingSecretValues(unlocked)
            importError = nil
            appState.showToast(unlocked.isEmpty ? "Imported the key" : "Unlocked \(Self.secretValues(unlocked.count))")
        } catch {
            importError = error.localizedDescription
        }
    }

    private func importKeyFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            importKey(try String(contentsOf: url, encoding: .utf8))
        } catch {
            importError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func environmentDetail(env: Binding<APIEnvironment>) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Name:")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Environment Name", text: env.name)
                    .textFieldStyle(.roundedBorder)

                Spacer()

                Button {
                    appState.selectEnvironment(env.wrappedValue.id)
                } label: {
                    Text(appState.activeEnvironmentID == env.wrappedValue.id ? "Active" : "Set Active")
                }
                .liquidGlassButton()
                .controlSize(.small)
                .disabled(appState.activeEnvironmentID == env.wrappedValue.id)
                .pointerCursor(.pointingHand, enabled: appState.activeEnvironmentID != env.wrappedValue.id)
            }
            .padding(12)

            Divider()

            HStack(spacing: 8) {
                Spacer().frame(width: 22)
                Text("Variable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Value")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Secret")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .center)
                Button {
                    env.wrappedValue.variables.append(EnvironmentVariable())
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .hoverHighlight(cornerRadius: 5)
                .frame(width: Self.actionColumnWidth)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.3))

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(env.variables) { $variable in
                        HStack(spacing: 8) {
                            Toggle("", isOn: $variable.isEnabled)
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .frame(width: 22)
                                .pointerCursor(.pointingHand)

                            TextField("key", text: $variable.key)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))

                            if variable.isSecret {
                                SecureField("value", text: $variable.value)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.callout, design: .monospaced))
                            } else {
                                TextField("value", text: $variable.value)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.callout, design: .monospaced))
                            }

                            Toggle("", isOn: $variable.isSecret)
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .frame(width: 48)
                                .pointerCursor(.pointingHand)

                            Button {
                                let targetID = variable.id
                                env.wrappedValue.variables.removeAll { $0.id == targetID }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(5)
                            }
                            .buttonStyle(.borderless)
                            .hoverHighlight(cornerRadius: 5, isDestructive: true)
                            .frame(width: Self.actionColumnWidth)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        Divider().opacity(0.4)
                    }
                }
            }
        }
    }

    private func importPostmanEnv() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                let env = try PostmanImporter.importEnvironment(from: data)
                draftEnvs.append(env)
                selectedEnvID = env.id
                importError = nil
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
