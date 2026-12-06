import SwiftUI
import PostwomanCore

/// Pre-request and Post-response JavaScript editors with a snippet menu, like Postman's Scripts tab.
struct ScriptsEditorView: View {
    @Binding var scripts: RequestScripts
    /// Collections and folders whose scripts also run around this request, outermost first.
    var inheritedFrom: [String] = []

    @AppStorage("postwoman.scripts.phase") private var phase: ScriptPhase = .preRequest

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                GlassSegmentedBar(items: ScriptPhase.allCases, selection: $phase) { item, isSelected in
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                        if RequestScripts.hasCode(scripts.code(for: item)) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 5, height: 5)
                        }
                    }
                }
                .padding(.vertical, 2)
                .accessibilityLabel("Script")

                Spacer(minLength: 8)

                Menu {
                    ForEach(ScriptSnippet.all(for: phase)) { snippet in
                        Button(snippet.title) { insert(snippet) }
                    }
                } label: {
                    Label("Snippets", systemImage: "text.badge.plus")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .hoverHighlight(cornerRadius: 6)
                .help("Insert a ready-made script")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.25))

            Divider()

            CodeTextEditor(
                text: Binding(
                    get: { scripts.code(for: phase) },
                    set: { scripts.setCode($0, for: phase) }
                ),
                isEditable: true,
                highlightJavaScript: true
            )
            .id(phase)
            .overlay(alignment: .topLeading) {
                if scripts.code(for: phase).isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }
            }

            footer
        }
    }

    private var placeholder: String {
        switch phase {
        case .preRequest:
            return """
            // Runs before the request is sent.
            // pm.environment.set("timestamp", Date.now());
            // pm.request.headers.upsert({ key: "X-Trace-Id", value: "42" });
            """
        case .postResponse:
            return """
            // Runs after the response arrives.
            // pm.test("Status code is 200", () => {
            //     pm.response.to.have.status(200);
            // });
            """
        }
    }

    @ViewBuilder
    private var footer: some View {
        let note = phase == .preRequest
            ? "Changes to pm.request apply to this send only. ⌘/ comments lines."
            : "Results appear in the response's Tests tab, console.log output in the Console."
        Divider()
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
            if inheritedFrom.isEmpty {
                Text(note)
            } else {
                Text("Runs after the scripts of \(inheritedFrom.joined(separator: " → ")). \(note)")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func insert(_ snippet: ScriptSnippet) {
        let current = scripts.code(for: phase)
        let trimmed = current.trimmingCharacters(in: .newlines)
        let joined = trimmed.isEmpty ? snippet.code : trimmed + "\n\n" + snippet.code
        scripts.setCode(joined + "\n", for: phase)
    }
}

/// A ready-made script from the Snippets menu.
struct ScriptSnippet: Identifiable {
    let title: String
    let code: String
    var id: String { title }

    static func all(for phase: ScriptPhase) -> [ScriptSnippet] {
        switch phase {
        case .preRequest: return preRequest + common
        case .postResponse: return postResponse + common
        }
    }

    private static let preRequest: [ScriptSnippet] = [
        ScriptSnippet(title: "Set an environment variable", code: """
        pm.environment.set("variable_key", "variable_value");
        """),
        ScriptSnippet(title: "Set a variable for this request", code: """
        pm.variables.set("variable_key", "variable_value");
        """),
        ScriptSnippet(title: "Add or replace a header", code: """
        pm.request.headers.upsert({ key: "X-Request-Id", value: Date.now().toString() });
        """),
        ScriptSnippet(title: "Add a query parameter", code: """
        pm.request.url.query.upsert({ key: "param", value: "value" });
        """),
        ScriptSnippet(title: "Get a token with pm.sendRequest", code: """
        pm.sendRequest({
            url: pm.variables.replaceIn("{{base_url}}/auth/token"),
            method: "POST",
            header: { "Content-Type": "application/json" },
            body: { mode: "raw", raw: JSON.stringify({ username: "user", password: "password" }) }
        }, (error, response) => {
            if (error) {
                console.error(error);
                return;
            }
            pm.environment.set("token", response.json().access_token);
        });
        """),
        ScriptSnippet(title: "Skip the request", code: """
        if (!pm.environment.get("token")) {
            pm.execution.skipRequest();
        }
        """),
        ScriptSnippet(title: "Log the request", code: """
        console.log(pm.request.method, pm.request.url.toString());
        """),
    ]

    private static let postResponse: [ScriptSnippet] = [
        ScriptSnippet(title: "Status code is 200", code: """
        pm.test("Status code is 200", () => {
            pm.response.to.have.status(200);
        });
        """),
        ScriptSnippet(title: "Response time is below 500 ms", code: """
        pm.test("Response time is below 500 ms", () => {
            pm.expect(pm.response.responseTime).to.be.below(500);
        });
        """),
        ScriptSnippet(title: "Body contains a string", code: """
        pm.test("Body contains a string", () => {
            pm.expect(pm.response.text()).to.include("string_you_want_to_search");
        });
        """),
        ScriptSnippet(title: "JSON value check", code: """
        pm.test("JSON value check", () => {
            const json = pm.response.json();
            pm.expect(json.value).to.eql(100);
        });
        """),
        ScriptSnippet(title: "Content-Type header is present", code: """
        pm.test("Content-Type header is present", () => {
            pm.response.to.have.header("Content-Type");
        });
        """),
        ScriptSnippet(title: "Save a value from the response", code: """
        const json = pm.response.json();
        pm.environment.set("token", json.token);
        """),
        ScriptSnippet(title: "Log the response", code: """
        console.log(pm.response.code, pm.response.json());
        """),
    ]

    private static let common: [ScriptSnippet] = [
        ScriptSnippet(title: "Get a variable", code: """
        const value = pm.variables.get("variable_key");
        """),
        ScriptSnippet(title: "Remove an environment variable", code: """
        pm.environment.unset("variable_key");
        """),
    ]
}

/// Edits the scripts of a collection or folder; they run around every request inside it.
struct ScriptsSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let owner: ScriptOwner
    @State private var scripts = RequestScripts()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isCollection ? "folder.fill" : "folder")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scripts — \(appState.title(of: owner))")
                        .font(.headline)
                    Text(isCollection
                         ? "Run around every request in this collection, before the folders' and the request's own scripts."
                         : "Run around every request in this folder, after the collection's scripts and before the request's own.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)

            Divider()

            ScriptsEditorView(scripts: $scripts)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    appState.setScripts(scripts, of: owner)
                    appState.showToast("Saved scripts")
                    dismiss()
                }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 560)
        .onAppear {
            scripts = appState.scripts(of: owner) ?? RequestScripts()
        }
    }

    private var isCollection: Bool {
        if case .collection = owner { return true }
        return false
    }
}
