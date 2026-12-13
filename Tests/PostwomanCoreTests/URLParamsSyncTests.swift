import Foundation
import Testing
@testable import PostwomanCore

@Suite("URL bar ⇄ Params")
struct URLParamsSyncTests {
    /// Types `text` at the end of the URL bar's `existing` text, one character at a time.
    private func type(_ text: String, after existing: String = "", into request: inout APIRequest) {
        var typed = existing
        for character in text {
            typed.append(character)
            URLBuilder.applyURLText(typed, to: &request)
            // The bar keeps showing exactly what was typed at every step.
            #expect(URLBuilder.urlText(typed, matchesBaseURL: request.url, queryParams: request.queryParams), "\(typed)")
        }
    }

    @Test func typingAQueryFillsParams() {
        var request = APIRequest(kind: .webSocket, queryParams: [])
        type("wss://gateway.example.com/api/ws?token=", into: &request)
        #expect(request.url == "wss://gateway.example.com/api/ws")
        #expect(request.queryParams.map(\.key) == ["token"])
        #expect(request.queryParams.map(\.value) == [""])

        let tokenRow = request.queryParams[0].id
        type("abc%2Bdef&lang=ru", after: "wss://gateway.example.com/api/ws?token=", into: &request)
        #expect(request.queryParams.map(\.key) == ["token", "lang"])
        #expect(request.queryParams.map(\.value) == ["abc%2Bdef", "ru"])
        // Editing the query updates rows in place instead of re-creating them.
        #expect(request.queryParams[0].id == tokenRow)
    }

    @Test func removingTheQueryEmptiesParamsButKeepsDisabledRows() {
        var request = APIRequest(url: "https://api.example.com/items", queryParams: [
            KeyValuePair(key: "limit", value: "10"),
            KeyValuePair(key: "debug", value: "1", isEnabled: false),
            KeyValuePair(key: "page", value: "2"),
        ])
        #expect(URLBuilder.displayURL(baseURL: request.url, queryParams: request.queryParams)
            == "https://api.example.com/items?limit=10&page=2")

        URLBuilder.applyURLText("https://api.example.com/items?limit=20", to: &request)
        #expect(request.queryParams.map(\.key) == ["limit", "debug"])
        #expect(request.queryParams.map(\.value) == ["20", "1"])
        #expect(request.queryParams[1].isEnabled == false)

        URLBuilder.applyURLText("https://api.example.com/items", to: &request)
        #expect(request.queryParams.map(\.key) == ["debug"])
    }

    @Test func emptyRowsAndKeylessPairsStayOutOfTheURL() {
        var request = APIRequest(url: "https://x.dev", queryParams: [KeyValuePair(key: "a", value: "1"), KeyValuePair()])
        #expect(URLBuilder.displayURL(baseURL: request.url, queryParams: request.queryParams) == "https://x.dev?a=1")

        URLBuilder.applyURLText("https://x.dev?a=1&=orphan&b", to: &request)
        #expect(request.queryParams.map(\.key) == ["a", "", "b"])
        #expect(URLBuilder.urlText("https://x.dev?a=1&=orphan&b", matchesBaseURL: request.url, queryParams: request.queryParams))
    }

    @Test func tableEditsShowInTheURL() {
        let params = [
            KeyValuePair(key: "q", value: "rock & roll"),
            KeyValuePair(key: "a=b", value: "x#y"),
            KeyValuePair(key: "user", value: "{{user}}"),
        ]
        let shown = URLBuilder.displayURL(baseURL: "{{host}}/search", queryParams: params)
        #expect(shown == "{{host}}/search?q=rock %26 roll&a%3Db=x%23y&user={{user}}")

        // Typing that text back changes nothing on the wire.
        var request = APIRequest(url: "{{host}}/search", queryParams: [])
        URLBuilder.applyURLText(shown, to: &request)
        let fromTable = try? URLBuilder.buildURL(rawURL: "{{host}}/search", queryParams: params, variables: ["host": "https://x.dev", "user": "ann"])
        let fromBar = try? URLBuilder.buildURL(rawURL: request.url, queryParams: request.queryParams, variables: ["host": "https://x.dev", "user": "ann"])
        #expect(fromTable?.absoluteString == "https://x.dev/search?q=rock%20%26%20roll&a%3Db=x%23y&user=ann")
        #expect(fromBar == fromTable)
    }

    @Test func sendsTypedEscapesUnchanged() throws {
        let url = try URLBuilder.buildURL(rawURL: "https://x.dev/ws", queryParams: [
            KeyValuePair(key: "token", value: "abc%2Bdef=="),
            KeyValuePair(key: "plus", value: "a+b"),
            KeyValuePair(key: "percent", value: "100%"),
            KeyValuePair(key: "name", value: "Тест"),
        ])
        #expect(url.absoluteString == "https://x.dev/ws?token=abc%2Bdef==&plus=a+b&percent=100%25&name=%D0%A2%D0%B5%D1%81%D1%82")
    }

    @Test func savedRequestsWithAQueryInTheURLMoveItToParams() throws {
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(APIRequest(
            url: "wss://gateway.example.com/api/ws?token=abc%2B1&lang",
            queryParams: [KeyValuePair(key: "extra", value: "1", isEnabled: false)]
        ))) as! [String: Any]
        stored["url"] = "wss://gateway.example.com/api/ws?token=abc%2B1&lang"
        let decoded = try JSONDecoder().decode(APIRequest.self, from: JSONSerialization.data(withJSONObject: stored))
        #expect(decoded.url == "wss://gateway.example.com/api/ws")
        #expect(decoded.queryParams.map(\.key) == ["token", "lang", "extra"])
        #expect(decoded.queryParams.map(\.value) == ["abc%2B1", "", "1"])
        #expect(decoded.queryParams.map(\.isEnabled) == [true, true, false])
    }
}
