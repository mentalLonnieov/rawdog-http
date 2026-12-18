import Foundation
import Testing
@testable import RawdogCore

@Suite("Dynamic variables")
struct DynamicVariableTests {
    @Test func buildsFreshUUIDsForEachOccurrenceInAnHTTPRequest() throws {
        let request = APIRequest(
            method: .post,
            url: "https://example.test/items/{{$randomUUID}}",
            queryParams: [KeyValuePair(key: "id", value: "{{$guid}}")],
            headers: [KeyValuePair(key: "X-Trace", value: "{{$randomUUID}}")],
            body: RequestBody(type: .json, rawText: #"{"id":"{{$guid}}"}"#)
        )

        var generated: Set<UUID> = []
        for _ in 0..<2 {
            let built = try HTTPClient.makeURLRequest(from: request)
            let url = try #require(built.url)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let queryValue = try #require(parts.queryItems?.first?.value)
            let headerValue = try #require(built.value(forHTTPHeaderField: "X-Trace"))
            let body = try JSONDecoder().decode([String: String].self, from: #require(built.httpBody))
            let bodyValue = try #require(body["id"])
            for value in [url.lastPathComponent, queryValue, headerValue, bodyValue] {
                let uuid = try #require(UUID(uuidString: value))
                #expect(uuid.uuid.6 >> 4 == 4)
                #expect(uuid.uuid.8 >> 6 == 2)
                #expect(generated.insert(uuid).inserted)
            }
        }
    }

    @Test func generatesUnixAndUTCISOTimeAndAnIntegerInRange() throws {
        let before = Date()
        let values = VariableResolver.resolve("{{$timestamp}}|{{$isoTimestamp}}|{{$randomInt}}", variables: [:])
            .components(separatedBy: "|")
        let after = Date()
        try #require(values.count == 3)

        let timestamp = try #require(Int(values[0]))
        #expect((Int(before.timeIntervalSince1970)...Int(after.timeIntervalSince1970)).contains(timestamp))
        #expect(values[1].hasSuffix("Z"))
        let date = try Date.ISO8601FormatStyle().parse(values[1])
        #expect((before.addingTimeInterval(-1)...after).contains(date))
        #expect((0...1000).contains(try #require(Int(values[2]))))
    }

    @Test func usesCustomBoundsInTheURLAndJSONBody() throws {
        var request = APIRequest(
            method: .post,
            body: RequestBody(type: .json, rawText: #"{"sample":{{$randomInt(100, 700)}}}"#)
        )
        URLBuilder.applyURLText("https://example.test/items/{{$randomInt(-30, -30)}}?id={{$randomInt(700,700)}}", to: &request)

        let built = try HTTPClient.makeURLRequest(from: request)
        #expect(built.url?.absoluteString == "https://example.test/items/-30?id=700")
        let body = try JSONDecoder().decode([String: Int].self, from: #require(built.httpBody))
        #expect((100...700).contains(try #require(body["sample"])))
    }

    @Test(arguments: ["$randomInt(700, 100)", "$randomInt(1)", "$randomInt(, 1)", "$randomInt(1, 2, 3)",
                      "$randomInt(1.5, 2)", "$randomInt(1, \(Int.max)0)"])
    func leavesInvalidBoundsUnresolved(_ name: String) {
        let template = "{{\(name)}}"
        let result = VariableResolver.resolveDetailed(template, variables: [:])
        #expect(result.resolved == template)
        #expect(result.unresolvedNames == [name])
        #expect(VariableResolver.unresolvedNames(in: template, variables: [:]) == [name])
    }

    @Test func acceptsSignedIntegerLimitsAndExactUserOverrides() throws {
        let limits = "{{$randomInt(\(Int.min), \(Int.max))}}"
        #expect(Int(VariableResolver.resolve(limits, variables: [:])) != nil)

        let fixed = "$randomInt(+2, +2)"
        #expect(VariableResolver.resolve("{{\(fixed)}}", variables: [:]) == "2")
        #expect(VariableResolver.resolve("{{\(fixed)}}", variables: [fixed: "override"]) == "override")
    }

    @Test func userValuesOverrideBuiltInsAndBareNamesStayAvailable() {
        let template = "💬{{$guid}}/{{$randomUUID}}/{{guid}}/{{$unknown}}/{{$unknown}}"
        let variables = ["$guid": "", "$randomUUID": "saved"]
        let result = VariableResolver.resolveDetailed(template, variables: variables)
        #expect(result.resolved == "💬/saved/{{guid}}/{{$unknown}}/{{$unknown}}")
        #expect(result.unresolvedNames == ["guid", "$unknown"])
        #expect(VariableResolver.unresolvedNames(in: template, variables: [:]) == result.unresolvedNames)
        #expect(VariableResolver.tokens(in: template).first == VariableToken(name: "$guid", range: NSRange(location: 2, length: 9)))
    }

    @Test func unresolvedCURLKeepsDynamicPlaceholders() {
        let request = APIRequest(
            method: .post,
            url: "https://example.test/{{$guid}}",
            headers: [KeyValuePair(key: "X-Trace", value: "{{$randomUUID}}")],
            body: RequestBody(type: .raw, rawText: "{{$timestamp}}")
        )

        let template = CurlConverter.toCurl(request, resolveVariables: false)
        #expect(template.contains("https://example.test/{{$guid}}"))
        #expect(template.contains("X-Trace: {{$randomUUID}}"))
        #expect(template.contains("--data-raw '{{$timestamp}}'"))
        #expect(!CurlConverter.toCurl(request).contains("{{$"))
    }
}
