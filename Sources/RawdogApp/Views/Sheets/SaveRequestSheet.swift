import SwiftUI
import RawdogCore

struct SaveRequestSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var selectedCollectionID: UUID?
    @State private var selectedFolderID: UUID?
    @State private var newCollectionName: String = ""
    @State private var showInlineNewCollection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Request")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("Request Name")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Get User Profile", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Collection")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(showInlineNewCollection ? "Cancel" : "+ New Collection") {
                        showInlineNewCollection.toggle()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .hoverHighlight(cornerRadius: 5)
                }

                if showInlineNewCollection {
                    HStack {
                        TextField("Collection name", text: $newCollectionName)
                            .textFieldStyle(.roundedBorder)
                        Button("Create") {
                            appState.createCollection(name: newCollectionName)
                            if let last = appState.collections.last {
                                selectedCollectionID = last.id
                                selectedFolderID = nil
                            }
                            newCollectionName = ""
                            showInlineNewCollection = false
                        }
                        .liquidGlassButton()
                        .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .pointerCursor(.pointingHand, enabled: !newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Picker("Collection", selection: $selectedCollectionID) {
                        ForEach(appState.collections) { col in
                            Text(col.name).tag(Optional(col.id))
                        }
                    }
                    .labelsHidden()
                    .pointerCursor(.pointingHand)
                }
            }

            if let cid = selectedCollectionID,
               let collection = appState.collections.first(where: { $0.id == cid }),
               !collection.folders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Folder (Optional)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Folder", selection: $selectedFolderID) {
                        Text("Root of \(collection.name)").tag(Optional<UUID>.none)
                        ForEach(flattenedFolders(collection.folders, prefix: "")) { item in
                            Text(item.title).tag(Optional(item.id))
                        }
                    }
                    .labelsHidden()
                    .pointerCursor(.pointingHand)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .liquidGlassButton()
                    .pointerCursor(.pointingHand)
                Button("Save") {
                    guard let cid = selectedCollectionID else { return }
                    if appState.saveActiveRequestAs(name: name, collectionID: cid, folderID: selectedFolderID) {
                        dismiss()
                    }
                }
                .liquidGlassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedCollectionID == nil)
                .pointerCursor(.pointingHand, enabled: selectedCollectionID != nil)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            let req = appState.activeRequest
            name = req.name == "Untitled Request" ? req.displayTitle : req.name
            selectedCollectionID = appState.collections.first?.id
        }
    }

    private struct FolderOption: Identifiable {
        let id: UUID
        let title: String
    }

    private func flattenedFolders(_ folders: [RequestFolder], prefix: String) -> [FolderOption] {
        var result: [FolderOption] = []
        for f in folders {
            let label = prefix.isEmpty ? f.name : "\(prefix) / \(f.name)"
            result.append(FolderOption(id: f.id, title: label))
            result.append(contentsOf: flattenedFolders(f.folders, prefix: label))
        }
        return result
    }
}
