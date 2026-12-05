import SwiftUI
import AppKit
import PostwomanCore

struct KeyValueEditorView: View {
    @Binding var items: [KeyValuePair]
    var keyPlaceholder: String = "Key"
    var valuePlaceholder: String = "Value"
    var emptyHint: String = "No items yet."

    var body: some View {
        VStack(spacing: 0) {
            // Header strip
            HStack(spacing: 8) {
                Spacer().frame(width: 22)
                Text(keyPlaceholder)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(valuePlaceholder)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    items.append(KeyValuePair())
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
            .background(.quaternary.opacity(0.35))

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Text(emptyHint)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Add Row") {
                        items.append(KeyValuePair())
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($items) { $item in
                            HStack(spacing: 8) {
                                Toggle("", isOn: $item.isEnabled)
                                    .toggleStyle(.checkbox)
                                    .labelsHidden()
                                    .frame(width: 22)
                                    .pointerCursor(.pointingHand)

                                VariableTextField(text: $item.key, placeholder: keyPlaceholder, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                    .inputFieldChrome()
                                    .opacity(item.isEnabled ? 1 : 0.5)

                                VariableTextField(text: $item.value, placeholder: valuePlaceholder, font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                    .inputFieldChrome()
                                    .opacity(item.isEnabled ? 1 : 0.5)

                                Button {
                                    let targetID = item.id
                                    items.removeAll { $0.id == targetID }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(5)
                                }
                                .buttonStyle(.borderless)
                                .hoverHighlight(cornerRadius: 5, isDestructive: true)
                                .help("Remove row")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)

                            Divider().opacity(0.4)
                        }

                        HStack {
                            Button {
                                items.append(KeyValuePair())
                            } label: {
                                Label("Add Row", systemImage: "plus.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                            }
                            .buttonStyle(.borderless)
                            .hoverHighlight(cornerRadius: 5)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }
}

struct MultipartEditorView: View {
    @Binding var fields: [MultipartField]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer().frame(width: 22)
                Text("Field")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Type")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 74, alignment: .leading)
                Text("Value / File")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    fields.append(MultipartField())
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
            .background(.quaternary.opacity(0.35))

            Divider()

            if fields.isEmpty {
                VStack(spacing: 8) {
                    Text("No multipart form fields.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Add Field") {
                        fields.append(MultipartField())
                    }
                    .liquidGlassButton()
                    .controlSize(.small)
                    .pointerCursor(.pointingHand)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach($fields) { $field in
                            HStack(spacing: 8) {
                                Toggle("", isOn: $field.isEnabled)
                                    .toggleStyle(.checkbox)
                                    .labelsHidden()
                                    .frame(width: 22)
                                    .pointerCursor(.pointingHand)

                                VariableTextField(text: $field.key, placeholder: "Field name", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                    .inputFieldChrome()

                                Picker("", selection: $field.kind) {
                                    ForEach(MultipartValueKind.allCases, id: \.self) { kind in
                                        Text(kind.rawValue).tag(kind)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 74)
                                .pointerCursor(.pointingHand)

                                if field.kind == .file {
                                    HStack(spacing: 6) {
                                        Text(field.value.isEmpty ? "No file selected" : URL(fileURLWithPath: field.value).lastPathComponent)
                                            .font(.callout)
                                            .foregroundStyle(field.value.isEmpty ? .secondary : .primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)

                                        Button("Choose…") {
                                            let panel = NSOpenPanel()
                                            panel.allowsMultipleSelection = false
                                            panel.canChooseDirectories = false
                                            if panel.runModal() == .OK, let url = panel.url {
                                                field.value = url.path
                                            }
                                        }
                                        .controlSize(.small)
                                        .hoverControl()
                                    }
                                } else {
                                    VariableTextField(text: $field.value, placeholder: "Value", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                        .inputFieldChrome()
                                }

                                Button {
                                    let targetID = field.id
                                    fields.removeAll { $0.id == targetID }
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
    }
}
