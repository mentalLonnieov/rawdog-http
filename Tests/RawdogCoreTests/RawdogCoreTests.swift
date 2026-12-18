import Foundation
import Network
import Testing
@testable import RawdogCore

@Suite("RawdogCore Tests")
struct RawdogCoreTests {
    @Test func infersURLSchemeFromTheHost() throws {
        let callback = try URLBuilder.buildURL(rawURL: "example.test/?next=https://other.test", queryParams: [])
        #expect(callback.host == "example.test")
        #expect(callback.scheme == "https")
        #expect(try URLBuilder.buildURL(rawURL: "localhost.example.test", queryParams: []).scheme == "https")
        #expect(try URLBuilder.buildURL(rawURL: "LOCALHOST:3000", queryParams: []).scheme == "http")
        #expect(throws: URLBuilderError.self) {
            try URLBuilder.buildURL(rawURL: "https:///path", queryParams: [])
        }
    }

    @Test func formEncodingPreservesLiteralPlusAndUnicode() throws {
        let request = APIRequest(method: .post, url: "https://example.test", body: RequestBody(
            type: .urlEncoded,
            formFields: [
                KeyValuePair(key: "a+b", value: "{{value}}"),
                KeyValuePair(key: "a+b", value: ""),
                KeyValuePair(key: "{{blank}}", value: "ignored"),
                KeyValuePair(key: "disabled", value: "ignored", isEnabled: false),
            ]
        ))
        let built = try HTTPClient.makeURLRequest(from: request, variables: ["value": "c+d e&é%", "blank": " "])
        let data = try #require(built.httpBody)
        #expect(String(decoding: data, as: UTF8.self) == "a%2Bb=c%2Bd+e%26%C3%A9%25&a%2Bb=")
    }

    @Test func minifiesJSONFragments() {
        #expect(JSONFormatter.minify(" true ") == "true")
        #expect(JSONFormatter.minify(#" "hello" "#) == #""hello""#)
    }

    @Test func multipartEncodesQuotedFieldNames() throws {
        let request = APIRequest(method: .post, url: "https://example.test", body: RequestBody(
            type: .multipart,
            multipartFields: [MultipartField(key: "line\r\n\"name", value: "text", kind: .text)]
        ))
        let built = try HTTPClient.makeURLRequest(from: request)
        let body = String(decoding: try #require(built.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"line%0D%0A%22name\"\r\n\r\ntext\r\n"))
    }

    @Test("VariableResolver replaces known variables and reports unresolved ones")
    func testVariableResolution() {
        let result = VariableResolver.resolveDetailed(
            "{{base_url}}/users/{{user_id}}?token={{missing_token}}",
            variables: [
                "base_url": "https://api.example.com",
                "user_id": "42"
            ]
        )
        #expect(result.resolved == "https://api.example.com/users/42?token={{missing_token}}")
        #expect(result.unresolvedNames == ["missing_token"])
    }

    @Test("URLBuilder builds URL with scheme inference, variables, query params, and API key")
    func testURLBuilder() throws {
        let auth = AuthConfig(
            type: .apiKey,
            apiKeyName: "api_key",
            apiKeyValue: "secret123",
            apiKeyLocation: .queryParam
        )
        let url = try URLBuilder.buildURL(
            rawURL: "{{host}}/v1/items",
            queryParams: [
                KeyValuePair(key: "limit", value: "10", isEnabled: true),
                KeyValuePair(key: "ignored", value: "x", isEnabled: false)
            ],
            auth: auth,
            variables: ["host": "localhost:8080"]
        )
        #expect(url.absoluteString == "http://localhost:8080/v1/items?limit=10&api_key=secret123")
    }

    @Test("URLBuilder splits query params cleanly while preserving variables")
    func testSplitURL() {
        let split = URLBuilder.splitBaseURLAndQueryParams(from: "{{base_url}}/search?q=swift%20ui&page=2")
        #expect(split.baseURL == "{{base_url}}/search")
        #expect(split.params.count == 2)
        #expect(split.params[0].key == "q")
        #expect(split.params[0].value == "swift ui")
        #expect(split.params[1].key == "page")
        #expect(split.params[1].value == "2")
    }

    @Test("HTTPClient builds URLRequest with Bearer auth and JSON body")
    func testBuildURLRequest() throws {
        let client = HTTPClient()
        let req = APIRequest(
            name: "Create Item",
            method: .post,
            url: "{{base}}/items",
            headers: [
                KeyValuePair(key: "X-Custom", value: "abc", isEnabled: true)
            ],
            body: RequestBody(
                type: .json,
                rawText: #"{"name":"{{item_name}}"}"#
            ),
            auth: AuthConfig(type: .bearer, bearerToken: "{{token}}")
        )

        let urlRequest = try client.buildURLRequest(
            from: req,
            variables: [
                "base": "https://api.test.local",
                "item_name": "Widget",
                "token": "jwt-xyz"
            ]
        )

        #expect(urlRequest.httpMethod == "POST")
        #expect(urlRequest.url?.absoluteString == "https://api.test.local/items")
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer jwt-xyz")
        #expect(urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(urlRequest.value(forHTTPHeaderField: "X-Custom") == "abc")
        let bodyString = String(data: urlRequest.httpBody ?? Data(), encoding: .utf8)
        #expect(bodyString == #"{"name":"Widget"}"#)
    }

    @Test("CurlConverter parses multiline cURL command and exports back")
    func testCurlRoundTrip() throws {
        let curlInput = """
        curl -X POST 'https://api.example.com/v1/login?remember=true' \\
          -H 'Authorization: Bearer my-secret-token' \\
          -H 'Content-Type: application/json' \\
          --data-raw '{"email":"user@example.com","password":"123"}'
        """

        let parsed = try CurlConverter.parse(curlInput)
        #expect(parsed.method == .post)
        #expect(parsed.url == "https://api.example.com/v1/login")
        #expect(parsed.queryParams.count == 1)
        #expect(parsed.queryParams[0].key == "remember")
        #expect(parsed.queryParams[0].value == "true")
        #expect(parsed.auth.type == .bearer)
        #expect(parsed.auth.bearerToken == "my-secret-token")
        #expect(parsed.body.type == .json)
        #expect(parsed.body.rawText.contains("user@example.com"))

        let exported = CurlConverter.toCurl(parsed)
        #expect(exported.contains("curl --request POST"))
        #expect(exported.contains("Authorization: Bearer my-secret-token"))
    }

    @Test("PostmanImporter parses Postman v2.1 collection and environment")
    func testPostmanImport() throws {
        let collectionJSON = #"""
        {
          "info": {
            "name": "Sample Service",
            "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
          },
          "item": [
            {
              "name": "Users",
              "item": [
                {
                  "name": "List Users",
                  "request": {
                    "method": "GET",
                    "header": [
                      { "key": "X-Client", "value": "ios" }
                    ],
                    "url": {
                      "raw": "{{base_url}}/users?active=1",
                      "query": [
                        { "key": "active", "value": "1" }
                      ]
                    },
                    "auth": {
                      "type": "bearer",
                      "bearer": [
                        { "key": "token", "value": "{{token}}" }
                      ]
                    }
                  }
                }
              ]
            }
          ]
        }
        """#

        let collection = try PostmanImporter.importCollection(from: Data(collectionJSON.utf8))
        #expect(collection.name == "Sample Service")
        #expect(collection.folders.count == 1)
        #expect(collection.folders[0].name == "Users")
        #expect(collection.folders[0].requests.count == 1)
        let req = collection.folders[0].requests[0]
        #expect(req.name == "List Users")
        #expect(req.method == .get)
        #expect(req.url == "{{base_url}}/users")
        #expect(req.queryParams.first?.key == "active")
        #expect(req.auth.type == .bearer)
        #expect(req.auth.bearerToken == "{{token}}")

        let envJSON = #"""
        {
          "name": "Staging",
          "values": [
            { "key": "base_url", "value": "https://staging.example.com", "enabled": true },
            { "key": "token", "value": "abc", "type": "secret", "enabled": true }
          ]
        }
        """#
        let env = try PostmanImporter.importEnvironment(from: Data(envJSON.utf8))
        #expect(env.name == "Staging")
        #expect(env.variables.count == 2)
        #expect(env.variables[1].isSecret == true)
    }

    @Test("PersistenceStore saves and loads snapshot cleanly")
    func testPersistenceStore() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawdogTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersistenceStore(baseDirectory: tempDir)
        let initial = store.loadAll()
        #expect(!initial.collections.isEmpty)
        #expect(!initial.environments.isEmpty)

        var custom = initial.collections
        custom.append(RequestCollection(name: "Custom API"))
        store.saveCollections(custom)

        let reloaded = store.loadAll()
        #expect(reloaded.collections.count == custom.count)
        #expect(reloaded.collections.last?.name == "Custom API")
    }

    @Test("JSONFormatter validates, pretty prints, and minifies")
    func testJSONFormatter() {
        let ugly = #"{"b":1,"a":"hello"}"#
        let pretty = JSONFormatter.prettyPrint(ugly)
        #expect(pretty != nil)
        #expect(pretty?.contains("\n") == true)
        #expect(JSONFormatter.minify(pretty ?? "") == #"{"a":"hello","b":1}"# || JSONFormatter.minify(pretty ?? "") == #"{"b":1,"a":"hello"}"#)
        #expect(JSONFormatter.validate(ugly) == nil)
        #expect(JSONFormatter.validate("{bad json") != nil)
    }

    @Test("PostmanExporter exports collection v2.1 and round-trips through PostmanImporter")
    func testPostmanCollectionExportRoundTrip() throws {
        let getUsers = APIRequest(
            name: "Get Users",
            method: .get,
            url: "{{base_url}}/users",
            queryParams: [
                KeyValuePair(key: "page", value: "1", isEnabled: true),
                KeyValuePair(key: "debug", value: "true", isEnabled: false)
            ],
            headers: [
                KeyValuePair(key: "Accept", value: "application/json", isEnabled: true)
            ],
            auth: AuthConfig(type: .bearer, bearerToken: "{{token}}")
        )

        let createPost = APIRequest(
            name: "Create Post",
            method: .post,
            url: "{{base_url}}/posts",
            headers: [
                KeyValuePair(key: "Content-Type", value: "application/json", isEnabled: true)
            ],
            body: RequestBody(
                type: .json,
                rawText: #"{"title":"Hello"}"#
            ),
            auth: AuthConfig(
                type: .apiKey,
                apiKeyName: "X-API-Key",
                apiKeyValue: "secret",
                apiKeyLocation: .queryParam
            )
        )

        let formReq = APIRequest(
            name: "Login Form",
            method: .post,
            url: "https://auth.example.com/token",
            body: RequestBody(
                type: .urlEncoded,
                formFields: [
                    KeyValuePair(key: "grant_type", value: "password", isEnabled: true)
                ]
            ),
            auth: AuthConfig(type: .basic, basicUsername: "alice", basicPassword: "pw")
        )

        let collection = RequestCollection(
            name: "My Exported API",
            requests: [getUsers],
            folders: [
                RequestFolder(
                    name: "Write Ops",
                    requests: [createPost, formReq]
                )
            ]
        )

        let exportedData = try PostmanExporter.exportCollection(collection)
        let reimported = try PostmanImporter.importCollection(from: exportedData)

        #expect(reimported.name == "My Exported API")
        #expect(reimported.requests.count == 1)
        #expect(reimported.requests[0].name == "Get Users")
        #expect(reimported.requests[0].method == .get)
        #expect(reimported.requests[0].url == "{{base_url}}/users")
        #expect(reimported.requests[0].queryParams.count == 2)
        #expect(reimported.requests[0].queryParams[0].isEnabled == true)
        #expect(reimported.requests[0].queryParams[1].isEnabled == false)
        #expect(reimported.requests[0].auth.type == .bearer)
        #expect(reimported.requests[0].auth.bearerToken == "{{token}}")

        #expect(reimported.folders.count == 1)
        #expect(reimported.folders[0].name == "Write Ops")
        #expect(reimported.folders[0].requests.count == 2)

        let post = reimported.folders[0].requests[0]
        #expect(post.body.type == .json)
        #expect(post.body.rawText == #"{"title":"Hello"}"#)
        #expect(post.auth.type == .apiKey)
        #expect(post.auth.apiKeyLocation == .queryParam)

        let form = reimported.folders[0].requests[1]
        #expect(form.body.type == .urlEncoded)
        #expect(form.body.formFields.first?.key == "grant_type")
        #expect(form.auth.type == .basic)
        #expect(form.auth.basicUsername == "alice")
        #expect(form.auth.basicPassword == "pw")

        #expect(PostmanExporter.suggestedFilename(for: collection) == "My Exported API.postman_collection.json")
    }

    @Test("JSONFormatter strips // comments safely while preserving URLs in strings")
    func testJSONComments() throws {
        let jsonc = #"""
        {
          // Leading comment
          "url": "https://example.com/path//segment", // inline comment
          "escaped": "quote \" // not a comment",
          "enabled": true,
          // "commentedOutLastField": 123
        }
        """#

        #expect(JSONFormatter.validate(jsonc) == nil)

        let sanitized = JSONFormatter.sanitizeJSONC(jsonc)
        let data = try #require(sanitized.data(using: .utf8))
        let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(parsed["url"] as? String == "https://example.com/path//segment")
        #expect(parsed["escaped"] as? String == #"quote " // not a comment"#)
        #expect(parsed["enabled"] as? Bool == true)
        #expect(parsed["commentedOutLastField"] == nil)

        let minified = try #require(JSONFormatter.minify(jsonc))
        #expect(!minified.contains("Leading comment"))
        #expect(minified.contains("https://example.com/path//segment"))
    }

    @Test("HTTPClient and CurlConverter strip JSON // comments before sending/exporting")
    func testHTTPClientAndCurlStripJSONComments() throws {
        let req = APIRequest(
            name: "Commented JSON",
            method: .post,
            url: "https://api.example.com/test",
            body: RequestBody(
                type: .json,
                rawText: #"""
                {
                  // "debug": true,
                  "name": "{{user}}",
                  "site": "https://rawdog.local" // keep string slashes
                }
                """#
            )
        )

        let client = HTTPClient()
        let urlReq = try client.buildURLRequest(from: req, variables: ["user": "Nikita"])
        let bodyData = try #require(urlReq.httpBody)
        let bodyObj = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(bodyObj["name"] as? String == "Nikita")
        #expect(bodyObj["site"] as? String == "https://rawdog.local")
        #expect(bodyObj["debug"] == nil)

        let curl = CurlConverter.toCurl(req, variables: ["user": "Nikita"])
        #expect(!curl.contains("keep string slashes"))
        #expect(curl.contains("https://rawdog.local"))
    }

    @Test("JSONFormatter toggles // line comments with indentation preservation")
    func testToggleLineComments() {
        let input = """
        {
          "a": 1,
          "b": 2
        }
        """
        let ns = input as NSString
        let rangeOfB = ns.range(of: "\"b\": 2")
        let commented = JSONFormatter.toggleLineComments(in: input, selectedRange: rangeOfB)
        #expect(commented.newText.contains("  // \"b\": 2"))

        let uncommented = JSONFormatter.toggleLineComments(in: commented.newText, selectedRange: commented.newSelectedRange)
        #expect(uncommented.newText == input)
    }

    @Test("JSONFormatter prettyPrint(Data) indents a response body like Beautify")
    func testResponseBodyUsesBeautifyIndent() throws {
        let body = Data(#"{"z":1,"a":{"url":"https://x.io/a","list":[1,2]}}"#.utf8)
        let pretty = try #require(JSONFormatter.prettyPrint(body))
        let expected = """
        {
            "z": 1,
            "a": {
                "url": "https://x.io/a",
                "list": [
                    1,
                    2
                ]
            }
        }
        """
        #expect(pretty == expected)
    }

    @Test("JSONFormatter prettyPrint preserves // comments, inline comments, and key order")
    func testBeautifyPreservesCommentsAndOrder() throws {
        let messy = """
        {"z":1,// inline comment
        // "disabled": true,
        "a":{"nested":[]},"empty":{},"list":[1,
        // 2,
        3]
        // trailing comment
        }
        """

        let pretty = try #require(JSONFormatter.prettyPrint(messy))
        let expected = """
        {
            "z": 1, // inline comment
            // "disabled": true,
            "a": {
                "nested": []
            },
            "empty": {},
            "list": [
                1,
                // 2,
                3
            ]
            // trailing comment
        }
        """
        #expect(pretty == expected)
    }

    @Test("VariableResolver finds {{tokens}} with UTF-16 ranges")
    func testVariableTokens() {
        let input = "Привет {{base_url}}/users/{{id}}?q={{missing-var}}&x={{ not a var }}"
        let tokens = VariableResolver.tokens(in: input)
        #expect(tokens.map(\.name) == ["base_url", "id", "missing-var"])
        let ns = input as NSString
        #expect(tokens.map { ns.substring(with: $0.range) } == ["{{base_url}}", "{{id}}", "{{missing-var}}"])
        #expect(VariableResolver.tokens(in: "no vars here").isEmpty)
    }

    @Test("A tab is dirty only while it differs from its last saved state")
    func testTabDirtyTracksBaseline() throws {
        let saved = APIRequest(url: "https://api.example.com/users", headers: [KeyValuePair(key: "Accept", value: "application/json")])
        var tab = RequestTabState(request: saved, savedRequestID: saved.id)
        #expect(!tab.isDirty)

        tab.request.url += "/42"
        tab.request.updatedAt = Date().addingTimeInterval(60)
        #expect(tab.isDirty)

        // Undo the edit by hand: same content, fresh timestamp.
        tab.request.url = "https://api.example.com/users"
        #expect(!tab.isDirty)

        // Removing a header and re-adding an identical row gives it a new id; still clean.
        tab.request.headers = [KeyValuePair(key: "Accept", value: "application/json")]
        #expect(!tab.isDirty)

        tab.request.method = .post
        tab.markSaved()
        #expect(!tab.isDirty)
        tab.request.method = .get
        #expect(tab.isDirty)

        tab.markUnsaved()
        tab.request.method = .post
        #expect(tab.isDirty)

        #expect(RequestTabState(request: saved, isDirty: true).isDirty)
    }

    @Test("Tab baselines survive encoding and legacy workspaces still decode")
    func testTabStateCoding() throws {
        var tab = RequestTabState(request: APIRequest(url: "https://a.example"))
        tab.request.url = "https://b.example"
        let decoded = try JSONDecoder().decode(RequestTabState.self, from: JSONEncoder().encode(tab))
        #expect(decoded == tab)
        #expect(decoded.isDirty)
        #expect(decoded.request.url == "https://b.example")

        let request = try String(decoding: JSONEncoder().encode(APIRequest(url: "https://c.example")), as: UTF8.self)
        let id = UUID().uuidString
        let clean = try JSONDecoder().decode(RequestTabState.self, from: Data(#"{"id":"\#(id)","request":\#(request),"isDirty":false}"#.utf8))
        #expect(!clean.isDirty)
        let dirty = try JSONDecoder().decode(RequestTabState.self, from: Data(#"{"id":"\#(id)","request":\#(request),"isDirty":true}"#.utf8))
        #expect(dirty.isDirty)
    }
    @Test("SentRequest captures the resolved method, URL, sorted headers and body")
    func testSentRequestFromURLRequest() throws {
        let req = APIRequest(
            method: .post,
            url: "{{base}}/items",
            headers: [
                KeyValuePair(key: "X-Zeta", value: "z"),
                KeyValuePair(key: "accept", value: "application/json"),
            ],
            body: RequestBody(type: .raw, rawText: "hello {{name}}")
        )
        let urlRequest = try HTTPClient().buildURLRequest(
            from: req,
            variables: ["base": "https://api.test.local", "name": "world"]
        )
        let sent = SentRequest(urlRequest)

        #expect(sent.method == "POST")
        #expect(sent.url == "https://api.test.local/items")
        #expect(sent.headers.map(\.key) == ["Accept", "Content-Type", "X-Zeta"]) // URLRequest canonicalizes names
        #expect(sent.body.flatMap { String(data: $0, encoding: .utf8) } == "hello world")
    }

    @Test("HTTPClient reports the sent request and network hop for a real exchange")
    func testSendCapturesNetworkDetails() async throws {
        let server = try OneShotHTTPServer(response: "HTTP/1.1 201 Created\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
        defer { server.stop() }
        let port = try await server.start()

        let response = await HTTPClient().send(
            request: APIRequest(method: .get, url: "http://127.0.0.1:\(port)/ping?x={{x}}"),
            variables: ["x": "1"]
        )

        #expect(response.errorMessage == nil)
        #expect(response.statusCode == 201)
        #expect(response.sentRequest?.url == "http://127.0.0.1:\(port)/ping?x=1")
        let hop = try #require(response.transactions.last)
        #expect(hop.statusCode == 201)
        #expect(hop.remoteAddress == "127.0.0.1")
        #expect(hop.remotePort == Int(port))
        #expect(hop.networkProtocol == "http/1.1")
        #expect(hop.requestHeaders.contains { $0.key == "Host" })
        #expect(hop.timings.totalMs != nil)
    }

    @Test("Folder path to a request in a collection")
    func testFolderPathToRequest() {
        let atRoot = APIRequest(name: "Root")
        let deep = APIRequest(name: "Create Payment")
        let collection = RequestCollection(
            name: "BNPL",
            requests: [atRoot],
            folders: [
                RequestFolder(name: "empty"),
                RequestFolder(name: "api", folders: [
                    RequestFolder(name: "split", folders: [
                        RequestFolder(name: "payment", requests: [deep]),
                    ]),
                ]),
            ]
        )

        #expect(collection.folderPath(toRequest: atRoot.id) == [])
        #expect(collection.folderPath(toRequest: deep.id) == ["api", "split", "payment"])
        #expect(collection.folderPath(toRequest: UUID()) == nil)
    }

    @Test("HTTPClient keeps the sent request when the connection fails")
    func testSendFailureKeepsSentRequest() async throws {
        // Port 9 (discard) is closed on a normal Mac, so the connection is refused at once.
        let response = await HTTPClient().send(
            request: APIRequest(method: .delete, url: "http://127.0.0.1:9/items/{{id}}", timeoutSeconds: 5),
            variables: ["id": "7"]
        )

        #expect(response.errorMessage != nil)
        #expect(response.sentRequest?.method == "DELETE")
        #expect(response.sentRequest?.url == "http://127.0.0.1:9/items/7")
    }
}

/// Minimal HTTP server on a random localhost port that answers every connection with a fixed response.
private final class OneShotHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let response: Data
    private let queue = DispatchQueue(label: "OneShotHTTPServer")

    init(response: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.response = Data(response.utf8)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [response, queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }
}
