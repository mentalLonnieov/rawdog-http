import Foundation
import RawdogCore
import Testing
@testable import RawdogApp

@MainActor
struct MemoryLifecycleTests {
    @Test func closesOnlyTheUndoActionsForTheSelectedTab() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(store: PersistenceStore(baseDirectory: directory))
        defer {
            state.flushPendingSaves()
            try? FileManager.default.removeItem(at: directory)
        }

        let manager = UndoManager()
        manager.groupsByEvent = false
        state.newTab(with: APIRequest(url: "https://example.invalid/one"))
        let firstTab = try #require(state.activeTabID)
        manager.beginUndoGrouping()
        #expect(state.pasteCurlIntoActiveRequest("curl https://example.invalid/new-one", undoManager: manager))
        manager.endUndoGrouping()

        state.newTab(with: APIRequest(url: "https://example.invalid/two"))
        let secondTab = try #require(state.activeTabID)
        manager.beginUndoGrouping()
        #expect(state.pasteCurlIntoActiveRequest("curl https://example.invalid/new-two", undoManager: manager))
        manager.endUndoGrouping()

        state.closeTab(secondTab)
        #expect(manager.canUndo)
        manager.undo()
        #expect(state.activeRequest.url == "https://example.invalid/one")
        manager.redo()
        #expect(state.activeRequest.url == "https://example.invalid/new-one")
        state.closeTab(firstTab)
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
    }

    @Test func releasesAnUndoManagerWhileItsTabIsStillOpen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(store: PersistenceStore(baseDirectory: directory))
        defer {
            state.flushPendingSaves()
            try? FileManager.default.removeItem(at: directory)
        }
        state.newTab(with: APIRequest(url: "https://example.invalid/initial"))
        var manager: UndoManager? = UndoManager()
        let observer = WeakReference(manager)
        do {
            let manager = try #require(manager)
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            #expect(state.pasteCurlIntoActiveRequest("curl https://example.invalid/replacement", undoManager: manager))
            manager.endUndoGrouping()
        }
        manager = nil
        #expect(observer.value == nil)
        #expect(state.activeRequest.url == "https://example.invalid/replacement")
    }

    @Test func anInFlightRequestDoesNotKeepTheWorkspaceAlive() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = PausedHTTPTransport()
        var state: AppState? = AppState(store: PersistenceStore(baseDirectory: directory), httpClient: transport)
        let observer = WeakReference(state)
        state?.newTab(with: APIRequest(url: "https://example.invalid/waiting"))
        state?.sendRequest(for: try #require(state?.activeTabID))
        var started = transport.started.makeAsyncIterator()
        _ = await started.next()

        state?.flushPendingSaves()
        state = nil
        #expect(observer.value == nil)

        await transport.finish()
        var finished = transport.finished.makeAsyncIterator()
        #expect(await finished.next() == true)
    }

    @Test func deletingACollectionDropsItsScriptVariables() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(store: PersistenceStore(baseDirectory: directory))
        defer {
            state.flushPendingSaves()
            try? FileManager.default.removeItem(at: directory)
        }
        state.createCollection(name: "Temporary")
        state.createCollection(name: "Other")
        let deleted = try #require(state.collections.first?.id)
        let kept = try #require(state.collections.last?.id)
        state.collectionVariables[deleted] = ["token": "temporary"]
        state.collectionVariables[kept] = ["token": "kept"]

        state.deleteCollection(id: deleted)
        #expect(state.collectionVariables == [kept: ["token": "kept"]])
    }

    @Test func evictsOldConsoleEntriesByTheirRetainedBytes() throws {
        let log = ConsoleLog()
        let body = String(repeating: "x", count: 8 << 20)
        for index in 0..<5 {
            let request = APIRequest(method: .post, url: "https://example.invalid/\(index)", body: .init(type: .raw, rawText: body))
            log.record(request: request, variables: [:], response: HTTPResponse(statusCode: 200))
        }

        #expect(log.entries.map(\.url) == (2..<5).map { "https://example.invalid/\($0)" })
        #expect(log.entries.reduce(0) { $0 + $1.byteCount } <= ConsoleLog.maxRetainedBytes)
        #expect(try #require(log.entries.last?.request).body.rawText == body)
        log.clear()
        for index in 0..<3 {
            let request = APIRequest(url: "https://example.invalid/\(index)", body: .init(type: .raw, rawText: body))
            log.record(request: request, variables: [:], response: HTTPResponse(statusCode: 200))
        }
        #expect(log.entries.count == 3)
    }

    @Test func preservesTheNetworkPreviewWhenTheFullRequestIsTooLarge() throws {
        let log = ConsoleLog()
        let body = String(repeating: "x", count: ConsoleLog.maxRetainedBytes)
        let data = Data(repeating: 65, count: 1 << 20)
        let request = APIRequest(method: .post, url: "https://example.invalid/large", body: .init(type: .raw, rawText: body))
        let sent = SentRequest(method: "POST", url: request.url, body: data)
        log.record(request: request, variables: ["large": body], response: HTTPResponse(statusCode: 200, bodyData: data, sentRequest: sent))

        let entry = try #require(log.entries.first)
        #expect(entry.request == nil)
        #expect(entry.variables.isEmpty)
        #expect(entry.url == request.url)
        #expect(entry.response.sentRequest?.body?.count == ConsoleLog.maxBodyBytes)
        #expect(entry.response.bodyData.count == ConsoleLog.maxBodyBytes)
        #expect(entry.truncatedRequestBytes == data.count)
        #expect(entry.truncatedResponseBytes == data.count)
    }
}

private final class WeakReference<Value: AnyObject> {
    weak var value: Value?

    init(_ value: Value?) {
        self.value = value
    }
}

private actor PausedHTTPTransport: HTTPTransport {
    nonisolated let started: AsyncStream<Void>
    nonisolated let finished: AsyncStream<Bool>
    private let starting: AsyncStream<Void>.Continuation
    private let finishing: AsyncStream<Bool>.Continuation
    private var pending: CheckedContinuation<Void, Never>?

    init() {
        (started, starting) = AsyncStream.makeStream()
        (finished, finishing) = AsyncStream.makeStream()
    }

    func send(request: APIRequest, variables: [String: String], secretNames: Set<String>) async -> HTTPResponse {
        await withCheckedContinuation {
            pending = $0
            starting.yield()
            starting.finish()
        }
        finishing.yield(Task.isCancelled)
        finishing.finish()
        return HTTPResponse(statusCode: 200)
    }

    func finish() {
        pending?.resume()
        pending = nil
    }
}
