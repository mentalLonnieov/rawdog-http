import Testing
@testable import RawdogCore

@Suite("cURL import")
struct CurlImportTests {
    @Test("Recognises cURL commands, not URLs")
    func detection() {
        #expect(CurlConverter.looksLikeCurlCommand("curl https://example.com"))
        #expect(CurlConverter.looksLikeCurlCommand("  CURL -X POST https://example.com\n"))
        #expect(CurlConverter.looksLikeCurlCommand("$ curl example.com"))
        #expect(CurlConverter.looksLikeCurlCommand("curl\\\n  --location 'https://example.com'"))
        #expect(!CurlConverter.looksLikeCurlCommand("https://curl.se/docs"))
        #expect(!CurlConverter.looksLikeCurlCommand("curl.se"))
        #expect(!CurlConverter.looksLikeCurlCommand("curl"))
    }

    @Test("Postman-style export")
    func postmanExport() throws {
        let request = try CurlConverter.parse("""
        curl --location --request PUT 'https://api.example.com/users/42?expand=roles&lang=ru' \\
        --header 'Content-Type: application/json' \\
        --header 'Authorization: Bearer abc.def' \\
        --data '{
            "name": "Nikita"
        }'
        """)
        #expect(request.method == .put)
        #expect(request.url == "https://api.example.com/users/42")
        #expect(request.queryParams.map(\.key) == ["expand", "lang"])
        #expect(request.headers.map(\.key) == ["Content-Type"])
        #expect(request.auth.type == .bearer)
        #expect(request.auth.bearerToken == "abc.def")
        #expect(request.body.type == .json)
        #expect(request.body.rawText.contains(#""name": "Nikita""#))
    }

    @Test("Chrome 'Copy as cURL' with $'…' quoting")
    func chromeExport() throws {
        let request = try CurlConverter.parse("""
        curl 'https://example.com/api/send' \\
          -H 'accept: */*' \\
          -H 'content-type: application/json' \\
          -b 'session=1; theme=dark' \\
          --data-raw $'{"text":"it\\'s a \\u00e9 test\\\\n"}' \\
          --compressed
        """)
        #expect(request.method == .post)
        #expect(request.url == "https://example.com/api/send")
        #expect(request.headers.map(\.key) == ["accept", "content-type", "Cookie"])
        #expect(request.headers[2].value == "session=1; theme=dark")
        #expect(request.body.type == .json)
        #expect(request.body.rawText.contains(#"it's a é test\n"#))
    }

    @Test("Plain -d data becomes a form, attached and combined short options")
    func shortOptions() throws {
        let request = try CurlConverter.parse("curl -sSL -XPATCH -HAccept:text/plain -d 'a=1&b=hello+world%21' -uuser:secret example.com/form")
        #expect(request.method == .patch)
        #expect(request.url == "example.com/form")
        #expect(request.headers.first?.key == "Accept")
        #expect(request.headers.first?.value == "text/plain")
        #expect(request.body.type == .urlEncoded)
        #expect(request.body.formFields.map(\.key) == ["a", "b"])
        #expect(request.body.formFields[1].value == "hello world!")
        #expect(request.auth.type == .basic)
        #expect(request.auth.basicUsername == "user")
        #expect(request.auth.basicPassword == "secret")
    }

    @Test("-G moves data into the query; ignored options keep their arguments")
    func getWithData() throws {
        let request = try CurlConverter.parse("curl -G -o /dev/null --max-time 10 https://example.com/search -d q=swift --data-urlencode 'tag=a b'")
        #expect(request.method == .get)
        #expect(request.url == "https://example.com/search")
        #expect(request.queryParams.map(\.key) == ["q", "tag"])
        #expect(request.queryParams[1].value == "a b")
        #expect(request.body.type == .none)
    }

    @Test("Multipart, --json, HEAD and raw bodies")
    func otherBodies() throws {
        let multipart = try CurlConverter.parse("curl -F 'file=@/tmp/a.png;type=image/png' -F name=test https://example.com/upload")
        #expect(multipart.method == .post)
        #expect(multipart.body.type == .multipart)
        #expect(multipart.body.multipartFields.map(\.value) == ["/tmp/a.png", "test"])
        #expect(multipart.body.multipartFields[0].kind == .file)

        let json = try CurlConverter.parse(#"curl --json '{"a":1}' https://example.com"#)
        #expect(json.body.type == .json)
        #expect(json.headers.map(\.key) == ["Content-Type", "Accept"])

        let head = try CurlConverter.parse("curl -I https://example.com")
        #expect(head.method == .head)

        let raw = try CurlConverter.parse("curl -H 'Content-Type: text/plain' -d 'hello there' https://example.com")
        #expect(raw.body.type == .raw)
        #expect(raw.body.rawText == "hello there")
    }

    @Test func exportsMultipartTextLiterally() throws {
        let original = try CurlConverter.parse("curl --form-string 'note=@today' https://example.test")
        let command = CurlConverter.toCurl(original)
        #expect(command.contains("--form-string"))
        let imported = try CurlConverter.parse(command)
        #expect(imported.body.multipartFields.first?.kind == .text)
        #expect(imported.body.multipartFields.first?.value == "@today")
    }

    @Test("Applying a cURL keeps the request's identity, name and scripts")
    func applyKeepsIdentity() throws {
        var existing = APIRequest(name: "Saved login", url: "https://old.example.com")
        existing.scripts.preRequest = "console.log(1)"
        let parsed = try CurlConverter.parse("curl -X DELETE https://new.example.com/items/1")
        let applied = CurlConverter.apply(parsed, onto: existing)
        #expect(applied.id == existing.id)
        #expect(applied.name == "Saved login")
        #expect(applied.scripts == existing.scripts)
        #expect(applied.method == .delete)
        #expect(applied.url == "https://new.example.com/items/1")

        let untitled = CurlConverter.apply(parsed, onto: APIRequest())
        #expect(untitled.name == "new.example.com/items/1")
    }

    @Test("A command without a URL is rejected")
    func missingURL() {
        #expect(throws: CurlParseError.self) {
            try CurlConverter.parse("curl -H 'Accept: x' -o out.txt")
        }
    }
}
