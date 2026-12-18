import Foundation
import RawdogCore

/// Render-ready response text, built once per response off the main thread.
/// Pretty-printing / content sniffing a large body costs tens of ms; doing it in `body`
/// on every redraw caused visible hitches.
struct ResponseRendering: Sendable {
    let contentType: ResponseContentType
    let prettyText: String
    let rawText: String

    init(_ response: HTTPResponse) {
        let type = response.detectedContentType
        let raw = response.rawString
        contentType = type
        rawText = raw ?? "<Binary data: \(response.formattedSize)>"
        if type == .json, let pretty = JSONFormatter.prettyPrint(response.bodyData) {
            prettyText = pretty
        } else if type == .html || type == .xml, let raw,
                  let pretty = MarkupFormatter.prettyPrint(raw, html: type == .html) {
            prettyText = pretty
        } else {
            prettyText = raw ?? ""
        }
    }
}

struct CompletedResponse: Sendable {
    let response: HTTPResponse
    let rendering: ResponseRendering
}

/// Executes the scripts and transport while AppState applies changes to the selected scopes.
struct RequestExecution {
    struct Scripts {
        var collectionID: UUID?
        var preRequest: [ScriptSource]
        var postResponse: [ScriptSource]
    }

    struct Result {
        let request: APIRequest
        let variables: [String: String]
        let completed: CompletedResponse
        let report: ScriptReport
    }

    let client: HTTPTransport

    @MainActor
    func run(
        _ originalRequest: APIRequest,
        scripts: Scripts,
        variables initialVariables: ScriptVariables,
        secretNames: Set<String>,
        info: ScriptRunner.Info,
        applyVariables: (ScriptVariables, ScriptVariables, ScriptPhase, inout ScriptReport) -> Void
    ) async -> Result? {
        guard !Task.isCancelled else { return nil }
        var request = originalRequest
        var variables = initialVariables
        var report = ScriptReport()
        var skipMessage: String?

        if !scripts.preRequest.isEmpty {
            let pre = await ScriptRunner.runInBackground(
                scripts.preRequest, phase: .preRequest, request: request, variables: variables, info: info
            )
            guard !Task.isCancelled else { return nil }
            report.append(pre)
            applyVariables(variables, pre.variables, .preRequest, &report)
            request = pre.request
            variables = pre.variables
            if let error = pre.errors.first {
                skipMessage = error.description
            } else if pre.skipRequest {
                skipMessage = "Skipped by the pre-request script (pm.execution.skipRequest())."
            }
        }

        let resolved = variables.resolved
        let response: HTTPResponse
        if let skipMessage {
            response = HTTPResponse(errorMessage: skipMessage)
        } else {
            response = await client.send(request: request, variables: resolved, secretNames: secretNames)
            guard !Task.isCancelled else { return nil }

            if !scripts.postResponse.isEmpty {
                let post = await ScriptRunner.runInBackground(
                    scripts.postResponse, phase: .postResponse, request: request, response: response, variables: variables, info: info
                )
                guard !Task.isCancelled else { return nil }
                report.append(post)
                applyVariables(variables, post.variables, .postResponse, &report)
            }
        }

        let formatter = Task.detached(priority: .userInitiated) {
            Task.isCancelled ? nil : ResponseRendering(response)
        }
        let rendering = await withTaskCancellationHandler {
            await formatter.value
        } onCancel: {
            formatter.cancel()
        }
        guard let rendering, !Task.isCancelled else { return nil }
        return Result(request: request, variables: resolved,
                      completed: CompletedResponse(response: response, rendering: rendering), report: report)
    }
}
