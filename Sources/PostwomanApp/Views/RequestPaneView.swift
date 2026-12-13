import SwiftUI
import AppKit
import PostwomanCore

enum RequestSubTab: String, CaseIterable, Identifiable {
    case params = "Params"
    case headers = "Headers"
    case body = "Body"
    case auth = "Auth"
    case scripts = "Scripts"
    case curl = "cURL"

    var id: String { rawValue }
}

struct RequestPaneView: View {
    @Environment(AppState.self) private var appState
    /// Kept across launches, like the script phase.
    @AppStorage("postwoman.request.subTab") private var selectedSubTab: RequestSubTab = .params
    @State private var showURLPreview = false
    @State private var resolveCurlVariables = true
    @State private var isURLFocused = false

    /// Shared height for the method menu and URL field so the glass capsules line up.
    private static let urlBarControlHeight: CGFloat = 32

    var body: some View {
        @Bindable var state = appState

        let requestBinding = Binding<APIRequest>(
            get: { state.activeRequest },
            set: { state.activeRequest = $0 }
        )

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                RequestBreadcrumbView()
                urlBar(request: requestBinding)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)

            Divider()

            subTabBar(request: state.activeRequest)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            Divider()

            Group {
                switch selectedSubTab {
                case .params:
                    KeyValueEditorView(
                        items: requestBinding.queryParams,
                        keyPlaceholder: "Parameter",
                        valuePlaceholder: "Value",
                        emptyHint: "No query parameters."
                    )
                case .headers:
                    KeyValueEditorView(
                        items: requestBinding.headers,
                        keyPlaceholder: "Header",
                        valuePlaceholder: "Value",
                        emptyHint: "No custom headers."
                    )
                case .body:
                    bodyEditor(request: requestBinding)
                case .auth:
                    authEditor(auth: requestBinding.auth)
                case .scripts:
                    ScriptsEditorView(
                        scripts: requestBinding.scripts,
                        inheritedFrom: appState.activeTab.map { appState.inheritedScriptOwners(ofTab: $0) } ?? []
                    )
                case .curl:
                    curlPreview(request: state.activeRequest)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.canvas)
    }

    @ViewBuilder
    private func urlBar(request: Binding<APIRequest>) -> some View {
        let vars = appState.activeVariables
        let resolution = VariableResolver.resolveDetailed(request.wrappedValue.url, variables: vars)
        let hasInlineQuery = request.wrappedValue.url.contains("?")

        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                MethodPicker(method: request.method, height: Self.urlBarControlHeight)

                // URL field
                HStack(spacing: 6) {
                    VariableTextField(
                        text: request.url,
                        placeholder: "https://api.example.com/v1/resource, {{base_url}}/users or paste a cURL command",
                        font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                        focusTrigger: appState.urlFocusTrigger,
                        onFocusChange: { isURLFocused = $0 },
                        onSubmit: { appState.sendOrCancelActiveRequest() },
                        onPasteText: { appState.pasteCurlIntoActiveRequest($0, undoManager: $1) },
                        focusAreaInset: CGSize(width: 14, height: 10)
                    )
                    .pointerCursor(.iBeam)

                    if hasInlineQuery {
                        Button("Extract Params") {
                            let split = URLBuilder.splitBaseURLAndQueryParams(from: request.wrappedValue.url)
                            request.wrappedValue.url = split.baseURL
                            request.wrappedValue.queryParams.append(contentsOf: split.params)
                            selectedSubTab = .params
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .hoverControl()
                        .help("Move URL query parameters into the Params tab")
                    }

                    if !resolution.unresolvedNames.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Unresolved variables: \(resolution.unresolvedNames.map { "{{\($0)}}" }.joined(separator: ", "))")
                    }

                    if !request.wrappedValue.url.isEmpty {
                        Button {
                            showURLPreview.toggle()
                        } label: {
                            Image(systemName: "eye")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(4)
                        }
                        .buttonStyle(.borderless)
                        .hoverHighlight(cornerRadius: 5)
                        .help("Preview resolved URL")
                        .popover(isPresented: $showURLPreview, arrowEdge: .bottom) {
                            let preview = URLBuilder.previewURLString(
                                rawURL: request.wrappedValue.url,
                                queryParams: request.wrappedValue.queryParams,
                                auth: request.wrappedValue.auth,
                                variables: vars
                            )
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Resolved URL")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(preview)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: 420, alignment: .leading)
                            }
                            .padding(10)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .frame(minHeight: Self.urlBarControlHeight)
                .liquidGlass(
                    tint: isURLFocused ? Color.accentColor.opacity(0.10) : nil,
                    interactive: false,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.accentColor.opacity(isURLFocused ? 0.55 : 0), lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .animation(.easeOut(duration: 0.15), value: isURLFocused)

                // Send / Cancel button
                Button {
                    appState.sendOrCancelActiveRequest()
                } label: {
                    HStack(spacing: 6) {
                        if appState.isActiveTabLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                            Text("Cancel")
                        } else {
                            Image(systemName: "paperplane.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Send")
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 92, minHeight: Self.urlBarControlHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .liquidGlass(
                    tint: appState.isActiveTabLoading ? .red : .accentColor,
                    in: Capsule()
                )
                .fixedSize()
                .animation(.easeOut(duration: 0.15), value: appState.isActiveTabLoading)
                .pointerCursor(.pointingHand)
                .help("Send Request (⌘↩)")

                // Save button
                Button {
                    appState.saveActiveRequest()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: Self.urlBarControlHeight, height: Self.urlBarControlHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .liquidGlass(in: Circle())
                .fixedSize()
                .pointerCursor(.pointingHand)
                .help("Save Request (⌘S)")
            }
        }
    }

    @ViewBuilder
    private func subTabBar(request: APIRequest) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassSegmentedBar(items: RequestSubTab.allCases, selection: $selectedSubTab) { tab, isSelected in
                    HStack(spacing: 5) {
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                        if let badge = badgeText(for: tab, request: request) {
                            Text(badge)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            Spacer(minLength: 4)

            // Timeout & redirect quick menu
            Menu {
                Toggle("Follow Redirects", isOn: Binding(
                    get: { appState.activeRequest.followRedirects },
                    set: { appState.activeRequest.followRedirects = $0 }
                ))
                Divider()
                Menu("Timeout: \(Int(appState.activeRequest.timeoutSeconds))s") {
                    ForEach([10.0, 30.0, 60.0, 120.0], id: \.self) { sec in
                        Button("\(Int(sec)) seconds") {
                            appState.activeRequest.timeoutSeconds = sec
                        }
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(5)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .hoverHighlight(cornerRadius: 6)
            .help("Request Options")
        }
    }

    private func badgeText(for tab: RequestSubTab, request: APIRequest) -> String? {
        switch tab {
        case .params:
            let count = request.queryParams.filter { $0.isEnabled && !$0.key.isEmpty }.count
            return count > 0 ? "\(count)" : nil
        case .headers:
            let count = request.headers.filter { $0.isEnabled && !$0.key.isEmpty }.count
            return count > 0 ? "\(count)" : nil
        case .body:
            return request.body.type == .none ? nil : request.body.type.rawValue
        case .auth:
            return request.auth.type == .none ? nil : "•"
        case .scripts:
            let count = ScriptPhase.allCases.filter { RequestScripts.hasCode(request.scripts.code(for: $0)) }.count
            return count > 0 ? "\(count)" : nil
        case .curl:
            return nil
        }
    }

    @ViewBuilder
    private func bodyEditor(request: Binding<APIRequest>) -> some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    bodyTypePicker(request: request)
                    Spacer(minLength: 8)
                    jsonBodyToolbar(request: request)
                }

                VStack(alignment: .leading, spacing: 6) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        bodyTypePicker(request: request)
                    }
                    if request.wrappedValue.body.type == .json {
                        HStack(spacing: 8) {
                            jsonBodyToolbar(request: request)
                            Spacer()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.25))

            Divider()

            switch request.wrappedValue.body.type {
            case .none:
                VStack(spacing: 6) {
                    Image(systemName: "doc")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("This request has no body.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .json:
                CodeTextEditor(
                    text: request.body.rawText,
                    isEditable: true,
                    highlightJSON: true,
                    highlightVariables: true
                )

            case .raw:
                CodeTextEditor(
                    text: request.body.rawText,
                    isEditable: true,
                    highlightJSON: false,
                    highlightVariables: true
                )

            case .urlEncoded:
                KeyValueEditorView(
                    items: request.body.formFields,
                    keyPlaceholder: "Field",
                    valuePlaceholder: "Value",
                    emptyHint: "No URL-encoded form fields."
                )

            case .multipart:
                MultipartEditorView(fields: request.body.multipartFields)
            }
        }
    }

    @ViewBuilder
    private func bodyTypePicker(request: Binding<APIRequest>) -> some View {
        GlassSegmentedBar(items: RequestBodyType.allCases, selection: request.body.type) { type, isSelected in
            Text(type.rawValue)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        .accessibilityLabel("Body Type")
    }

    @ViewBuilder
    private func jsonBodyToolbar(request: Binding<APIRequest>) -> some View {
        if request.wrappedValue.body.type == .json {
            HStack(spacing: 8) {
                let validationError = JSONFormatter.validate(request.wrappedValue.body.rawText)
                if let validationError {
                    Label("Invalid JSON", systemImage: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help(validationError)
                } else if !request.wrappedValue.body.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label("Valid JSON", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("Supports // comments (⌘/ to toggle)")
                }

                Text("// ⌘/")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Use // comments in JSON or press ⌘/ to comment/uncomment lines")

                // One glass capsule for both actions, like the toolbar's buttons.
                HStack(spacing: 2) {
                    GlassCapsuleTextButton(title: "Beautify", help: "Format the JSON with indentation") {
                        if let pretty = JSONFormatter.prettyPrint(request.wrappedValue.body.rawText) {
                            request.wrappedValue.body.rawText = pretty
                        }
                    }
                    GlassCapsuleTextButton(title: "Minify", help: "Remove whitespace from the JSON") {
                        if let compact = JSONFormatter.minify(request.wrappedValue.body.rawText) {
                            request.wrappedValue.body.rawText = compact
                        }
                    }
                }
                .padding(3)
                .liquidGlass(interactive: false, in: Capsule())
                .fixedSize()
                .disabled(validationError != nil)
            }
        }
    }

    @ViewBuilder
    private func authEditor(auth: Binding<AuthConfig>) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Authentication Type")
                        .font(.callout.weight(.medium))
                        .frame(width: 150, alignment: .leading)

                    Picker("", selection: auth.type) {
                        ForEach(AuthType.allCases) { type in
                            Text(type.rawValue).tag(type)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                    .pointerCursor(.pointingHand)
                }

                Divider()

                switch auth.wrappedValue.type {
                case .none:
                    Text("No authentication headers or query parameters will be added automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                case .bearer:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bearer Token")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        VariableTextField(text: auth.bearerToken, placeholder: "Token or {{api_token}}", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                            .inputFieldChrome()
                        Text("Sent as header: Authorization: Bearer <token>")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                case .basic:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Username")
                                .font(.callout)
                                .frame(width: 100, alignment: .leading)
                            VariableTextField(text: auth.basicUsername, placeholder: "Username", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                .inputFieldChrome()
                        }
                        HStack {
                            Text("Password")
                                .font(.callout)
                                .frame(width: 100, alignment: .leading)
                            SecureField("Password", text: auth.basicPassword)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: 460)

                case .apiKey:
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Key")
                                .font(.callout)
                                .frame(width: 100, alignment: .leading)
                            VariableTextField(text: auth.apiKeyName, placeholder: "X-API-Key", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                .inputFieldChrome()
                        }
                        HStack {
                            Text("Value")
                                .font(.callout)
                                .frame(width: 100, alignment: .leading)
                            VariableTextField(text: auth.apiKeyValue, placeholder: "Value or {{api_key}}", font: .monospacedSystemFont(ofSize: 12, weight: .regular))
                                .inputFieldChrome()
                        }
                        HStack {
                            Text("Add to")
                                .font(.callout)
                                .frame(width: 100, alignment: .leading)
                            GlassSegmentedBar(items: APIKeyLocation.allCases, selection: auth.apiKeyLocation) { location, isSelected in
                                Text(location.rawValue)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                            .accessibilityLabel("Add to")
                        }
                    }
                    .frame(maxWidth: 460)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func curlPreview(request: APIRequest) -> some View {
        let curlString = CurlConverter.toCurl(
            request,
            variables: appState.activeVariables,
            resolveVariables: resolveCurlVariables
        )

        VStack(spacing: 0) {
            HStack {
                Toggle("Resolve {{variables}}", isOn: $resolveCurlVariables)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .pointerCursor(.pointingHand)

                Spacer()

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(curlString, forType: .string)
                    appState.showToast("Copied cURL to clipboard")
                } label: {
                    Label("Copy cURL", systemImage: "doc.on.doc")
                }
                .liquidGlassButton()
                .controlSize(.small)
                .pointerCursor(.pointingHand)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.25))

            Divider()

            CodeTextEditor(
                text: .constant(curlString),
                isEditable: false,
                highlightJSON: false,
                highlightVariables: !resolveCurlVariables
            )
        }
    }
}

/// A text action inside a shared glass capsule: highlighted on hover, dimmed when disabled.
private struct GlassCapsuleTextButton: View {
    let title: String
    let help: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .hoverHighlight(cornerRadius: 12, enabled: isEnabled)
        .pointerCursor(.pointingHand, enabled: isEnabled)
        .help(help)
    }
}
