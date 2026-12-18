import Foundation
import JavaScriptCore

/// When a script runs: before the request is sent, or after its response arrives.
/// Raw values are Postman's event names, used in collection files and `pm.info.eventName`.
public enum ScriptPhase: String, CaseIterable, Codable, Sendable, Identifiable {
    case preRequest = "prerequest"
    case postResponse = "test"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .preRequest: return "Pre-request"
        case .postResponse: return "Post-response"
        }
    }
}

/// One script to run, with where it comes from ("Collection “Demo API”", "Request").
public struct ScriptSource: Equatable, Sendable {
    public var label: String
    public var code: String

    public init(label: String, code: String) {
        self.label = label
        self.code = code
    }
}

/// The variable scopes a script reads and writes, in Postman's order of precedence
/// (later wins): globals, collection, environment, local.
public struct ScriptVariables: Equatable, Sendable {
    public var globals: [String: String]
    public var collection: [String: String]
    public var environment: [String: String]
    /// `pm.variables.set` values: they live for this send only.
    public var local: [String: String]

    public init(
        globals: [String: String] = [:],
        collection: [String: String] = [:],
        environment: [String: String] = [:],
        local: [String: String] = [:]
    ) {
        self.globals = globals
        self.collection = collection
        self.environment = environment
        self.local = local
    }

    /// What `{{name}}` resolves to when the request is built.
    public var resolved: [String: String] {
        var result = globals
        result.merge(collection) { $1 }
        result.merge(environment) { $1 }
        result.merge(local) { $1 }
        return result
    }
}

public struct ScriptTestResult: Equatable, Sendable, Identifiable {
    public enum Status: String, Equatable, Sendable {
        case passed, failed, skipped
    }

    public var id = UUID()
    public var name: String
    public var status: Status
    public var message: String?
    public var source: String

    public init(name: String, status: Status, message: String? = nil, source: String) {
        self.name = name
        self.status = status
        self.message = message
        self.source = source
    }
}

public struct ScriptLogEntry: Equatable, Sendable, Identifiable {
    public enum Level: String, Equatable, Sendable {
        case log, info, warn, error
    }

    public var id = UUID()
    public var level: Level
    public var message: String
    public var source: String
    public var phase: ScriptPhase

    public init(level: Level, message: String, source: String, phase: ScriptPhase) {
        self.level = level
        self.message = message
        self.source = source
        self.phase = phase
    }
}

public struct ScriptError: Equatable, Sendable {
    public var source: String
    public var phase: ScriptPhase
    public var message: String
    /// Line in the script the error points at, counted from 1, when the engine reports one.
    public var line: Int?

    public init(source: String, phase: ScriptPhase, message: String, line: Int? = nil) {
        self.source = source
        self.phase = phase
        self.message = message
        self.line = line
    }

    public var description: String {
        let place = line.map { "\(source), line \($0)" } ?? source
        return "\(phase.title) script error in \(place): \(message)"
    }
}

/// What running the scripts of one phase produced.
public struct ScriptRunResult: Sendable {
    /// The request after pre-request scripts changed it; unchanged for post-response scripts.
    public var request: APIRequest
    public var variables: ScriptVariables
    public var tests: [ScriptTestResult]
    public var logs: [ScriptLogEntry]
    public var errors: [ScriptError]
    /// Set by `pm.execution.skipRequest()`.
    public var skipRequest: Bool

    public init(
        request: APIRequest,
        variables: ScriptVariables,
        tests: [ScriptTestResult] = [],
        logs: [ScriptLogEntry] = [],
        errors: [ScriptError] = [],
        skipRequest: Bool = false
    ) {
        self.request = request
        self.variables = variables
        self.tests = tests
        self.logs = logs
        self.errors = errors
        self.skipRequest = skipRequest
    }
}

/// Everything the scripts of one send produced, for the Tests tab and the console.
public struct ScriptReport: Equatable, Sendable {
    public var tests: [ScriptTestResult] = []
    public var logs: [ScriptLogEntry] = []
    public var errors: [ScriptError] = []

    public init(tests: [ScriptTestResult] = [], logs: [ScriptLogEntry] = [], errors: [ScriptError] = []) {
        self.tests = tests
        self.logs = logs
        self.errors = errors
    }

    public var isEmpty: Bool { tests.isEmpty && logs.isEmpty && errors.isEmpty }
    public var passedCount: Int { tests.filter { $0.status == .passed }.count }
    public var failedCount: Int { tests.filter { $0.status == .failed }.count }

    public mutating func append(_ result: ScriptRunResult) {
        tests += result.tests
        logs += result.logs
        errors += result.errors
    }
}

/// Runs request scripts in JavaScriptCore with a Postman-compatible `pm` API.
///
/// Each script gets a fresh context; variables and the request carry over from one script to the
/// next. Runs synchronously (`pm.sendRequest` blocks), so call it off the main thread.
public enum ScriptRunner {
    /// A script running longer than this is stopped (an endless loop would otherwise hang the send).
    public static let defaultTimeLimit: TimeInterval = 30

    public struct Info: Sendable {
        public var requestName: String
        public var requestID: String
        public var environmentName: String

        public init(requestName: String, requestID: String, environmentName: String = "") {
            self.requestName = requestName
            self.requestID = requestID
            self.environmentName = environmentName
        }
    }

    public static func run(
        _ scripts: [ScriptSource],
        phase: ScriptPhase,
        request: APIRequest,
        response: HTTPResponse? = nil,
        variables: ScriptVariables,
        info: Info,
        timeLimit: TimeInterval = defaultTimeLimit,
        cancellation: ScriptCancellation = ScriptCancellation()
    ) -> ScriptRunResult {
        var result = ScriptRunResult(request: request, variables: variables)
        let location = scripts.map(\.label)
        // Decoded once for all scripts and handed to JavaScript as a plain string, not inside the
        // JSON input: a large body would otherwise be escaped, copied and parsed twice.
        let responseBody = response.map { $0.rawString ?? "" }
        for script in scripts where RequestScripts.hasCode(script.code) {
            if cancellation.isCancelled { break }
            autoreleasepool {
                runOne(
                    script, phase: phase, response: response, responseBody: responseBody, info: info,
                    location: location, timeLimit: timeLimit, cancellation: cancellation, into: &result
                )
            }
            // A failing pre-request script stops the send, like in Postman.
            if phase == .preRequest && (!result.errors.isEmpty || result.skipRequest) { break }
        }
        return result
    }

    /// Runs the scripts on a background queue of their own, not on Swift's cooperative thread
    /// pool: a script can block for a long time (`pm.sendRequest`, a slow loop). Cancelling the
    /// calling task stops the script and any request it is waiting for.
    public static func runInBackground(
        _ scripts: [ScriptSource],
        phase: ScriptPhase,
        request: APIRequest,
        response: HTTPResponse? = nil,
        variables: ScriptVariables,
        info: Info,
        timeLimit: TimeInterval = defaultTimeLimit
    ) async -> ScriptRunResult {
        let cancellation = ScriptCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: run(
                        scripts, phase: phase, request: request, response: response, variables: variables,
                        info: info, timeLimit: timeLimit, cancellation: cancellation
                    ))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static let queue = DispatchQueue(label: "rawdog.scripts", qos: .userInitiated, attributes: .concurrent)

    // MARK: - One script

    private static func runOne(
        _ script: ScriptSource,
        phase: ScriptPhase,
        response: HTTPResponse?,
        responseBody: String?,
        info: Info,
        location: [String],
        timeLimit: TimeInterval,
        cancellation: ScriptCancellation,
        into result: inout ScriptRunResult
    ) {
        let machine = VirtualMachinePool.shared.take()
        guard let context = JSContext(virtualMachine: machine) else {
            result.errors.append(ScriptError(source: script.label, phase: phase, message: "Could not start the JavaScript engine."))
            return
        }
        let watchdog = Watchdog(cancellation: cancellation, timeLimit: timeLimit)
        let hasWatchdog = watchdog.install(on: context)
        defer {
            if hasWatchdog { Watchdog.uninstall(from: context) }
            context.exceptionHandler = nil
            // A machine whose script was stopped mid-way may still carry the stop request.
            VirtualMachinePool.shared.giveBack(machine, reusable: !watchdog.didStop)
        }

        var thrown: (message: String, line: Int?)?
        context.exceptionHandler = { _, exception in
            guard thrown == nil, let exception else { return }
            let line = exception.objectForKeyedSubscript("line")
            thrown = (
                exception.toString() ?? "Unknown error",
                line.map { $0.isNumber ? Int($0.toInt32()) : nil } ?? nil
            )
        }

        let input = makeInput(phase: phase, request: result.request, response: response, variables: result.variables, info: info, location: location)
        context.setObject(input, forKeyedSubscript: "__pw_input" as NSString)
        if let responseBody {
            context.setObject(responseBody, forKeyedSubscript: "__pw_response_body" as NSString)
        }
        let http: @convention(block) (String) -> String = { ScriptHTTP.perform($0, cancellation: cancellation) }
        context.setObject(http, forKeyedSubscript: "__pw_http" as NSString)
        let dynamicVariable: @convention(block) (String) -> String? = { DynamicVariable(name: $0)?.generate() }
        context.setObject(dynamicVariable, forKeyedSubscript: "__pw_dynamic_variable" as NSString)

        context.evaluateScript(ScriptPrelude.source, withSourceURL: URL(string: "rawdog://prelude.js"))
        if let thrown {
            result.errors.append(ScriptError(source: script.label, phase: phase, message: "Sandbox failed to start: \(thrown.message)"))
            return
        }

        // An async wrapper allows top-level `await pm.sendRequest(...)`; the user's code starts on
        // line 2, so reported lines are shifted back by one.
        let wrapped = "(async function () {\n\(script.code)\n})().then(null, function (e) { __pw_fail(e); });"
        context.evaluateScript(wrapped, withSourceURL: URL(string: "rawdog://script.js"))
        if thrown == nil && !watchdog.didStop {
            context.evaluateScript("__pw_runTimers();")
        }
        if cancellation.isCancelled { return }

        // Read what the script did so far even when it was stopped, so its output isn't lost.
        watchdog.allowCollecting()
        guard let output = context.evaluateScript("__pw_collect();")?.toString(),
              let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let message = watchdog.stopMessage ?? thrown?.message ?? "The script's results could not be read."
            result.errors.append(ScriptError(source: script.label, phase: phase, message: message, line: thrown?.line.map { max(1, $0 - 1) }))
            return
        }

        apply(json, script: script, phase: phase, into: &result)

        let scriptError = (json["error"] as? [String: Any]).map {
            (message: $0["message"] as? String ?? "Unknown error", line: $0["line"] as? Int)
        }
        if let message = watchdog.stopMessage {
            result.errors.append(ScriptError(source: script.label, phase: phase, message: message))
        } else if let failure = thrown ?? scriptError {
            result.errors.append(ScriptError(
                source: script.label,
                phase: phase,
                message: failure.message,
                line: failure.line.map { max(1, $0 - 1) }
            ))
        }
    }

    private static func apply(_ json: [String: Any], script: ScriptSource, phase: ScriptPhase, into result: inout ScriptRunResult) {
        if let vars = json["variables"] as? [String: Any] {
            result.variables = ScriptVariables(
                globals: stringDictionary(vars["globals"]),
                collection: stringDictionary(vars["collection"]),
                environment: stringDictionary(vars["environment"]),
                local: stringDictionary(vars["local"])
            )
        }
        for case let test as [String: Any] in json["tests"] as? [Any] ?? [] {
            result.tests.append(ScriptTestResult(
                name: test["name"] as? String ?? "",
                status: ScriptTestResult.Status(rawValue: test["status"] as? String ?? "") ?? .failed,
                message: test["message"] as? String,
                source: script.label
            ))
        }
        for case let log as [String: Any] in json["logs"] as? [Any] ?? [] {
            result.logs.append(ScriptLogEntry(
                level: ScriptLogEntry.Level(rawValue: log["level"] as? String ?? "") ?? .log,
                message: log["message"] as? String ?? "",
                source: script.label,
                phase: phase
            ))
        }
        if json["skip"] as? Bool == true {
            result.skipRequest = true
        }
        if phase == .preRequest, let request = json["request"] as? [String: Any] {
            applyRequest(request, to: &result.request)
        }
    }

    // MARK: - Request <-> JSON

    private static func makeInput(
        phase: ScriptPhase,
        request: APIRequest,
        response: HTTPResponse?,
        variables: ScriptVariables,
        info: Info,
        location: [String]
    ) -> String {
        func rows(_ pairs: [KeyValuePair]) -> [[String: Any]] {
            pairs.map { ["key": $0.key, "value": $0.value, "disabled": !$0.isEnabled] }
        }

        let mode: String
        let language: String
        switch request.body.type {
        case .none: mode = "none"; language = ""
        case .json: mode = "raw"; language = "json"
        case .raw: mode = "raw"; language = "text"
        case .urlEncoded: mode = "urlencoded"; language = ""
        case .multipart: mode = "formdata"; language = ""
        }

        var root: [String: Any] = [
            "phase": phase.rawValue,
            "info": [
                "requestName": info.requestName,
                "requestId": info.requestID,
                "environmentName": info.environmentName,
                "location": location
            ],
            "variables": [
                "globals": variables.globals,
                "collection": variables.collection,
                "environment": variables.environment,
                "local": variables.local
            ],
            "request": [
                "method": request.method.rawValue,
                "url": request.url,
                "query": rows(request.queryParams),
                "headers": rows(request.headers),
                "body": [
                    "mode": mode,
                    "language": language,
                    "raw": request.body.rawText,
                    "urlencoded": rows(request.body.formFields),
                    "formdata": request.body.multipartFields.map { field -> [String: Any] in
                        var row: [String: Any] = [
                            "key": field.key,
                            "value": field.kind == .text ? field.value : "",
                            "type": field.kind == .file ? "file" : "text",
                            "disabled": !field.isEnabled
                        ]
                        if field.kind == .file { row["src"] = field.value }
                        return row
                    }
                ]
            ]
        ]

        if let response {
            root["response"] = [
                "code": response.statusCode,
                "status": response.statusText,
                "headers": response.headers.map { ["key": $0.key, "value": $0.value] },
                "responseTime": Int(response.durationMs.rounded()),
                "responseSize": response.sizeBytes
            ]
        }

        guard let data = try? JSONSerialization.data(withJSONObject: root),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private static func applyRequest(_ json: [String: Any], to request: inout APIRequest) {
        func pairs(_ value: Any?) -> [KeyValuePair] {
            (value as? [[String: Any]] ?? []).map {
                KeyValuePair(
                    key: $0["key"] as? String ?? "",
                    value: $0["value"] as? String ?? "",
                    isEnabled: !($0["disabled"] as? Bool ?? false)
                )
            }
        }

        if let method = json["method"] as? String {
            request.method = HTTPMethod(rawValue: method.uppercased()) ?? request.method
        }
        if let url = json["url"] as? String { request.url = url }
        request.queryParams = pairs(json["query"])
        request.headers = pairs(json["headers"])

        guard let body = json["body"] as? [String: Any] else { return }
        request.body.rawText = body["raw"] as? String ?? ""
        request.body.formFields = pairs(body["urlencoded"])
        request.body.multipartFields = (body["formdata"] as? [[String: Any]] ?? []).map { row in
            let isFile = row["type"] as? String == "file"
            return MultipartField(
                key: row["key"] as? String ?? "",
                value: isFile ? (row["src"] as? String ?? row["value"] as? String ?? "") : (row["value"] as? String ?? ""),
                kind: isFile ? .file : .text,
                isEnabled: !(row["disabled"] as? Bool ?? false)
            )
        }
        switch body["mode"] as? String {
        case "raw":
            let language = (body["language"] as? String ?? "").lowercased()
            if language == "json" {
                request.body.type = .json
            } else if language.isEmpty || language == "text" {
                // Keep JSON bodies JSON when a script only rewrites the text.
                request.body.type = request.body.type == .json && language.isEmpty ? .json : .raw
            } else {
                request.body.type = .raw
            }
        case "urlencoded": request.body.type = .urlEncoded
        case "formdata": request.body.type = .multipart
        default: request.body.type = .none
        }
    }

    private static func stringDictionary(_ value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        return dict.reduce(into: [:]) { result, pair in
            result[pair.key] = pair.value as? String ?? "\(pair.value)"
        }
    }

}

/// Stops scripts started with `ScriptRunner.run(…, cancellation:)` and the requests they wait on.
public final class ScriptCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var tasks: [URLSessionTask] = []

    public init() {}

    public var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    public func cancel() {
        let running = lock.withLock {
            cancelled = true
            defer { tasks = [] }
            return tasks
        }
        running.forEach { $0.cancel() }
    }

    /// Tracks a `pm.sendRequest` task; false (and the task is not started) once cancelled.
    func register(_ task: URLSessionTask) -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            tasks.append(task)
            return true
        }
    }

    func unregister(_ task: URLSessionTask) {
        lock.withLock { tasks.removeAll { $0 === task } }
    }
}

/// JavaScript virtual machines kept for reuse. Creating one per script leaves about a kilobyte
/// behind in JavaScriptCore every time; a reused machine's garbage is collected normally.
/// Each machine runs one script at a time, so scripts of different tabs never wait on each other.
private final class VirtualMachinePool: @unchecked Sendable {
    static let shared = VirtualMachinePool()

    private let lock = NSLock()
    private var idle: [JSVirtualMachine] = []
    /// Enough for the usual one or two sends in flight; extra machines are dropped after use.
    private let maxIdle = 3

    func take() -> JSVirtualMachine {
        lock.withLock { idle.popLast() } ?? JSVirtualMachine()
    }

    func giveBack(_ machine: JSVirtualMachine, reusable: Bool) {
        guard reusable else { return }
        lock.withLock {
            if idle.count < maxIdle { idle.append(machine) }
        }
    }
}

/// Stops a running script when it is cancelled or runs past its time limit, using JavaScriptCore's
/// execution watchdog. `JSContextGroupSetExecutionTimeLimit` is exported by JavaScriptCore but not
/// in its public headers, so it is looked up at run time; without it scripts run unbounded.
private final class Watchdog: @unchecked Sendable {
    private typealias ShouldTerminate = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (OpaquePointer?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    private typealias ClearLimit = @convention(c) (OpaquePointer?) -> Void

    private static let setLimit: SetLimit? = symbol("JSContextGroupSetExecutionTimeLimit")
    private static let clearLimit: ClearLimit? = symbol("JSContextGroupClearExecutionTimeLimit")

    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil } // RTLD_DEFAULT
        return unsafeBitCast(pointer, to: T.self)
    }

    /// How often JavaScriptCore asks whether to stop: the delay before Cancel takes effect.
    private static let pollInterval: TimeInterval = 0.1
    /// Time `__pw_collect()` gets after a script was stopped for running too long.
    private static let collectGrace: TimeInterval = 2

    private let cancellation: ScriptCancellation
    private let timeLimit: TimeInterval
    private let lock = NSLock()
    private var deadline: Date
    private var stopReason: String?

    init(cancellation: ScriptCancellation, timeLimit: TimeInterval) {
        self.cancellation = cancellation
        self.timeLimit = timeLimit
        self.deadline = Date().addingTimeInterval(timeLimit > 0 ? timeLimit : .greatestFiniteMagnitude)
    }

    var didStop: Bool { lock.withLock { stopReason != nil } }
    var stopMessage: String? { lock.withLock { stopReason } }

    /// Gives `__pw_collect()` a short time of its own after a timeout.
    func allowCollecting() {
        lock.withLock { deadline = Date().addingTimeInterval(Self.collectGrace) }
    }

    func install(on context: JSContext) -> Bool {
        guard let setLimit = Self.setLimit else { return false }
        let group = JSContextGetGroup(context.jsGlobalContextRef)
        // The context holds no reference to the watchdog; `runOne` keeps it alive while it runs.
        setLimit(group, Self.pollInterval, Self.shouldTerminate, Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    static func uninstall(from context: JSContext) {
        clearLimit?(JSContextGetGroup(context.jsGlobalContextRef))
    }

    /// Called once per poll interval. JavaScriptCore doesn't re-arm the limit when the callback
    /// returns false, so it is set again here to keep polling.
    private static let shouldTerminate: ShouldTerminate = { context, info in
        guard let info else { return true }
        if Unmanaged<Watchdog>.fromOpaque(info).takeUnretainedValue().check() { return true }
        setLimit?(JSContextGetGroup(context), pollInterval, shouldTerminate, info)
        return false
    }

    private func check() -> Bool {
        if cancellation.isCancelled {
            lock.withLock { stopReason = stopReason ?? "Cancelled." }
            return true
        }
        return lock.withLock {
            guard Date() >= deadline else { return false }
            if stopReason == nil {
                stopReason = "Stopped after running longer than \(Int(timeLimit)) s. Check for an endless loop."
            }
            return true
        }
    }
}

/// Blocking HTTP for `pm.sendRequest`, called from the JavaScript thread.
enum ScriptHTTP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    /// Keeps credential headers from following a redirect to another site, as `HTTPClient` does.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let original = task.originalRequest else {
                completionHandler(request)
                return
            }
            let sensitive = RedirectPolicy.sensitiveHeaderNames(in: original.allHTTPHeaderFields ?? [:])
            completionHandler(RedirectPolicy.request(request, redirectedFrom: original, sensitiveHeaders: sensitive))
        }
    }

    private final class Outcome: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    static func perform(_ requestJSON: String, cancellation: ScriptCancellation) -> String {
        guard let data = requestJSON.data(using: .utf8),
              let spec = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encode(["error": "pm.sendRequest: the request could not be read"])
        }
        let rawURL = (spec["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let withScheme = rawURL.contains("://") ? rawURL : "http://\(rawURL)"
        guard let url = URL(string: withScheme) ?? URL(string: withScheme.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""),
              url.host != nil else {
            return encode(["error": "pm.sendRequest: invalid URL “\(rawURL)”"])
        }

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = spec["method"] as? String ?? "GET"
        for case let pair as [Any] in spec["headers"] as? [Any] ?? [] where pair.count == 2 {
            if let key = pair[0] as? String, let value = pair[1] as? String, !key.isEmpty {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        if let body = spec["body"] as? String {
            request.httpBody = Data(body.utf8)
        }

        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        let start = Date()
        let task = session.dataTask(with: request) { data, response, error in
            outcome.data = data
            outcome.response = response
            outcome.error = error
            done.signal()
        }
        guard cancellation.register(task) else {
            return encode(["error": "Cancelled."])
        }
        task.resume()
        done.wait()
        cancellation.unregister(task)
        let elapsedMs = Int((Date().timeIntervalSince(start) * 1000).rounded())

        if let error = outcome.error {
            let cancelled = (error as? URLError)?.code == .cancelled
            return encode(["error": cancelled ? "Cancelled." : error.localizedDescription])
        }
        guard let http = outcome.response as? HTTPURLResponse else {
            return encode(["error": "pm.sendRequest: received a non-HTTP response"])
        }
        let body = outcome.data ?? Data()
        let headers: [[String: String]] = http.allHeaderFields.compactMap { key, value in
            guard let key = key as? String else { return nil }
            return ["key": key, "value": "\(value)"]
        }
        return encode([
            "code": http.statusCode,
            "status": HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized,
            "headers": headers,
            "body": String(data: body, encoding: .utf8) ?? String(data: body, encoding: .isoLatin1) ?? "",
            "responseTime": elapsedMs,
            "responseSize": body.count
        ])
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return #"{"error":"pm.sendRequest failed"}"# }
        return text
    }
}
