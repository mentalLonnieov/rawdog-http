import SwiftUI
import AppKit
import PostwomanCore

struct EnvironmentsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draftEnvs: [APIEnvironment] = []
    @State private var selectedEnvID: UUID?
    @State private var importError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Environments & Variables")
                    .font(.headline)
                Spacer()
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
