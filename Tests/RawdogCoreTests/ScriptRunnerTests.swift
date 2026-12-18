import Foundation
import Testing
@testable import RawdogCore

@Suite("Request scripts")
struct ScriptRunnerTests {
    let info = ScriptRunner.Info(requestName: "Get Users", requestID: "1")

    func pre(_ code: String, request: APIRequest = APIRequest(url: "https://api.test/users"), variables: ScriptVariables = ScriptVariables()) -> ScriptRunResult {
        ScriptRunner.run([ScriptSource(label: "Request", code: code)], phase: .preRequest, request: request, variables: variables, info: info)
    }

    func post(_ code: String, response: HTTPResponse, variables: ScriptVariables = ScriptVariables()) -> ScriptRunResult {
        ScriptRunner.run([ScriptSource(label: "Request", code: code)], phase: .postResponse, request: APIRequest(), response: response, variables: variables, info: info)
    }

    let jsonResponse = HTTPResponse(
        statusCode: 200,
        statusText: "OK",
        headers: [KeyValuePair(key: "Content-Type", value: "application/json")],
        bodyData: Data(#"{"token":"abc","items":[1,2,3],"user":{"id":7,"name":"Ann"}}"#.utf8),
        durationMs: 120
    )

    @Test("pre-request script sets variables in every scope")
    func setsVariables() {
        let result = pre("""
        pm.environment.set('token', 'xyz');
        pm.globals.set('n', 5);
        pm.collectionVariables.set('obj', {a: 1});
        pm.variables.set('local', 'yes');
        pm.environment.unset('old');
        """, variables: ScriptVariables(environment: ["old": "1", "keep": "2"]))
        #expect(result.errors.isEmpty)
        #expect(result.variables.environment == ["token": "xyz", "keep": "2"])
        #expect(result.variables.globals == ["n": "5"])
        #expect(result.variables.collection == ["obj": #"{"a":1}"#])
        #expect(result.variables.local == ["local": "yes"])
        #expect(result.variables.resolved["local"] == "yes")
    }

    @Test("pm.variables.get follows Postman's precedence")
    func variablePrecedence() {
        let result = pre("""
        console.log(pm.variables.get('a'), pm.variables.get('b'), pm.variables.get('c'));
        console.log(pm.variables.replaceIn('{{a}}-{{missing}}'));
        """, variables: ScriptVariables(globals: ["a": "g", "b": "g", "c": "g"], collection: ["b": "c"], environment: ["c": "e"]))
        #expect(result.logs.map(\.message) == ["g c e", "g-{{missing}}"])
    }

    @Test func replaceInUsesDynamicVariablesWithScopePrecedence() throws {
        let result = pre("""
        pm.variables.set('$randomUUID', 'local');
        console.log(pm.variables.replaceIn('{{$randomUUID}}|{{$missing}}|{{randomInt}}'));
        console.log(pm.environment.replaceIn('{{$randomUUID}}/{{$timestamp}}'));
        pm.variables.set('generated', pm.variables.replaceIn('{{$guid}}|{{$guid}}|{{$isoTimestamp}}|{{$randomInt}}'));
        """, variables: ScriptVariables(environment: ["$randomUUID": "environment", "$timestamp": ""]))

        #expect(result.errors.isEmpty)
        #expect(result.logs.map(\.message) == ["local|{{$missing}}|{{randomInt}}", "environment/"])
        let generated = try #require(result.variables.local["generated"]).components(separatedBy: "|")
        try #require(generated.count == 4)
        let firstUUID = try #require(UUID(uuidString: generated[0]))
        let secondUUID = try #require(UUID(uuidString: generated[1]))
        #expect(firstUUID != secondUUID)
        #expect(generated[2].hasSuffix("Z"))
        #expect((0...1000).contains(try #require(Int(generated[3]))))
    }

    @Test func replaceInSupportsCustomIntegerBounds() {
        let result = pre("""
        pm.variables.set('$randomInt(5, 5)', 'override');
        console.log(pm.variables.replaceIn('{{$randomInt(-4, -4)}}|{{$randomInt(3, 2)}}|{{$randomInt(5, 5)}}'));
        console.log(pm.environment.replaceIn('{{$randomInt(700, 700)}}'));
        """)
        #expect(result.errors.isEmpty)
        #expect(result.logs.map(\.message) == ["-4|{{$randomInt(3, 2)}}|override", "700"])
    }

    @Test("pre-request script changes the request that is sent")
    func changesRequest() {
        var request = APIRequest(method: .get, url: "{{base}}/users", queryParams: [KeyValuePair(key: "page", value: "1")])
        request.body = RequestBody(type: .json, rawText: "{}")
        let result = pre("""
        pm.request.headers.add({key: 'X-Trace', value: '42'});
        pm.request.headers.upsert({key: 'accept', value: 'text/plain'});
        pm.request.url.query.upsert({key: 'page', value: '2'});
        pm.request.url.query.add({key: 'q', value: 'x'});
        pm.request.method = 'post';
        pm.request.body.raw = JSON.stringify({id: 1});
        console.log(pm.request.url.toString());
        """, request: request)
        #expect(result.errors.isEmpty)
        #expect(result.request.method == .post)
        #expect(result.request.headers.map { "\($0.key)=\($0.value)" } == ["Accept=text/plain", "X-Trace=42"])
        #expect(result.request.queryParams.map { "\($0.key)=\($0.value)" } == ["page=2", "q=x"])
        #expect(result.request.body.type == .json)
        #expect(result.request.body.rawText == #"{"id":1}"#)
        #expect(result.logs.first?.message == "{{base}}/users?page=2&q=x")
    }

    @Test("pm.request.url.update splits the query into params")
    func urlUpdate() {
        let result = pre("pm.request.url = 'https://other.test/a?x=1&y';")
        #expect(result.request.url == "https://other.test/a")
        #expect(result.request.queryParams.map { "\($0.key)=\($0.value)" } == ["x=1", "y="])
    }

    @Test("pm.test records passing, failing and skipped tests")
    func tests() {
        let result = post("""
        pm.test('status is 200', function () { pm.response.to.have.status(200); });
        pm.test('token present', () => { pm.expect(pm.response.json().token).to.eql('abc'); });
        pm.test('wrong status', () => pm.response.to.have.status(404));
        pm.test('fast', () => pm.expect(pm.response.responseTime).to.be.below(500));
        pm.test.skip('later');
        tests['legacy'] = responseCode.code === 200;
        """, response: jsonResponse)
        #expect(result.errors.isEmpty)
        #expect(result.tests.map(\.name) == ["status is 200", "token present", "wrong status", "fast", "later", "legacy"])
        #expect(result.tests.map(\.status) == [.passed, .passed, .failed, .passed, .skipped, .passed])
        #expect(result.tests[2].message == "AssertionError: expected response to have status code 404 but got 200")
    }

    @Test("chai-style expect covers the common assertions")
    func expectAssertions() {
        let result = post("""
        const body = pm.response.json();
        const cases = {
          a: () => pm.expect(body).to.be.an('object').that.has.property('user'),
          b: () => pm.expect(body.items).to.have.lengthOf(3),
          c: () => pm.expect(body.items).to.include(2),
          d: () => pm.expect(body.user).to.have.property('name', 'Ann'),
          e: () => pm.expect(body.user).to.deep.equal({id: 7, name: 'Ann'}),
          f: () => pm.expect(body.user).to.include.keys('id'),
          g: () => pm.expect(body.user).to.have.all.keys('id', 'name'),
          h: () => pm.expect('hello world').to.match(/world$/),
          i: () => pm.expect(5).to.be.within(1, 10),
          j: () => pm.expect(null).to.not.exist,
          k: () => pm.expect([]).to.be.empty,
          l: () => pm.expect('x').to.be.oneOf(['x', 'y']),
          m: () => pm.expect(body.items).to.have.length.above(2),
          n: () => pm.expect(pm.response).to.have.header('content-type', 'application/json'),
          o: () => pm.response.to.be.ok,
          p: () => pm.response.to.be.success,
          q: () => pm.response.to.have.jsonBody('user.id', 7),
          r: () => pm.expect(body.user.id).to.equal(8),
          s: () => pm.expect(body.items).to.not.include(2),
          t: () => pm.response.to.not.be.error,
        };
        Object.keys(cases).forEach(k => pm.test(k, cases[k]));
        """, response: jsonResponse)
        #expect(result.errors.isEmpty)
        let failed = result.tests.filter { $0.status == .failed }.map(\.name)
        #expect(failed == ["r", "s"])
        #expect(result.tests.first { $0.name == "r" }?.message == "AssertionError: expected 7 to equal 8")
    }

    @Test("console output and script errors are reported with their line")
    func errors() {
        let result = post("""
        console.log('before', {a: 1});
        console.warn('careful');
        undefinedFunction();
        """, response: jsonResponse)
        #expect(result.logs.map(\.level) == [.log, .warn])
        #expect(result.logs.first?.message == "before {\n  \"a\": 1\n}")
        #expect(result.errors.count == 1)
        #expect(result.errors.first?.line == 3)
        #expect(result.errors.first?.message.contains("undefinedFunction") == true)
    }

    @Test("a syntax error is reported instead of running the script")
    func syntaxError() {
        let result = pre("pm.environment.set('a', 1);\nlet = ;")
        #expect(result.errors.count == 1)
        #expect(result.variables.environment.isEmpty)
    }

    @Test("a failing pre-request script stops the later ones; post-response scripts all run")
    func chainStopsOnPreRequestError() {
        let scripts = [
            ScriptSource(label: "Collection", code: "pm.environment.set('a', '1'); throw new Error('boom');"),
            ScriptSource(label: "Request", code: "pm.environment.set('b', '2');"),
        ]
        let preResult = ScriptRunner.run(scripts, phase: .preRequest, request: APIRequest(), variables: ScriptVariables(), info: info)
        #expect(preResult.errors.map(\.source) == ["Collection"])
        #expect(preResult.errors.first?.message == "boom")
        #expect(preResult.variables.environment == ["a": "1"])

        let postResult = ScriptRunner.run(scripts, phase: .postResponse, request: APIRequest(), response: jsonResponse, variables: ScriptVariables(), info: info)
        #expect(postResult.variables.environment == ["a": "1", "b": "2"])
    }

    @Test("variables carry from one script to the next")
    func chainCarriesVariables() {
        let scripts = [
            ScriptSource(label: "Collection", code: "pm.variables.set('step', 'one');"),
            ScriptSource(label: "Folder", code: "pm.variables.set('step', pm.variables.get('step') + ',two');"),
            ScriptSource(label: "Request", code: "console.log(pm.variables.get('step'), pm.execution.location.join(' > '));"),
        ]
        let result = ScriptRunner.run(scripts, phase: .preRequest, request: APIRequest(), variables: ScriptVariables(), info: info)
        #expect(result.logs.map(\.message) == ["one,two Collection > Folder > Request"])
    }

    @Test("pm.execution.skipRequest marks the request as skipped")
    func skipRequest() {
        #expect(pre("pm.execution.skipRequest();").skipRequest)
    }

    @Test("timers, async code and base64 helpers work")
    func asyncAndHelpers() {
        let result = pre("""
        setTimeout(() => console.log('timer'), 100);
        await Promise.resolve();
        console.log('after await', btoa('user:pass'), atob('dXNlcjpwYXNz'));
        """)
        #expect(result.errors.isEmpty)
        #expect(result.logs.map(\.message) == ["after await dXNlcjpwYXNz user:pass", "timer"])
    }

    @Test("an endless loop is stopped by the time limit")
    func timeLimit() {
        let result = ScriptRunner.run(
            [ScriptSource(label: "Request", code: "while (true) {}")],
            phase: .preRequest, request: APIRequest(), variables: ScriptVariables(), info: info, timeLimit: 0.3
        )
        #expect(result.errors.count == 1)
    }

    @Test("a script stopped by the time limit keeps its output and its machine isn't reused")
    func timeLimitKeepsOutput() {
        let result = ScriptRunner.run(
            [ScriptSource(label: "Request", code: "console.log('started'); pm.environment.set('a', '1'); while (true) {}")],
            phase: .preRequest, request: APIRequest(), variables: ScriptVariables(), info: info, timeLimit: 0.3
        )
        #expect(result.logs.map(\.message) == ["started"])
        #expect(result.variables.environment == ["a": "1"])
        #expect(result.errors.first?.message.hasPrefix("Stopped after running longer than") == true)
        // The next script runs normally.
        #expect(pre("console.log('next');").logs.map(\.message) == ["next"])
    }

    @Test("cancelling the task stops a running script quickly")
    func cancellation() async {
        let task = Task {
            await ScriptRunner.runInBackground(
                [ScriptSource(label: "Request", code: "while (true) {}")],
                phase: .preRequest, request: APIRequest(), variables: ScriptVariables(), info: info, timeLimit: 30
            )
        }
        try? await Task.sleep(for: .milliseconds(150))
        let start = Date()
        task.cancel()
        let result = await task.value
        #expect(Date().timeIntervalSince(start) < 1)
        #expect(result.errors.isEmpty || result.errors.first?.message == "Cancelled.")
    }

    @Test("console output is capped so a log flood can't fill memory")
    func logCap() {
        let result = pre("for (let i = 0; i < 5000; i++) console.log(i); console.log('x'.repeat(20000));")
        #expect(result.logs.count == 1001)
        #expect(result.logs.last?.message == "4001 more console messages were dropped (the limit is 1000 per script).")
        let long = pre("console.log('x'.repeat(20000));").logs.first?.message ?? ""
        #expect(long.hasSuffix("… (10000 more characters)"))
    }

    @Test("a large response body reaches the script intact")
    func largeBody() {
        let body = "[" + (0..<50_000).map { #"{"id":\#($0),"name":"user \#($0)"}"# }.joined(separator: ",") + "]"
        let response = HTTPResponse(statusCode: 200, statusText: "OK", bodyData: Data(body.utf8))
        let result = post("pm.test('count', () => pm.expect(pm.response.json()).to.have.lengthOf(50000)); pm.test('text', () => pm.expect(pm.response.text().length).to.equal(\(body.utf16.count)));", response: response)
        #expect(result.tests.map(\.status) == [.passed, .passed])
    }

    @Test("empty scripts are skipped")
    func emptyScripts() {
        let result = pre("  \n ")
        #expect(result.errors.isEmpty && result.logs.isEmpty && result.tests.isEmpty)
    }

    @Test("scripts survive a Postman export and import at every level")
    func postmanRoundTrip() throws {
        let request = APIRequest(name: "R", url: "https://x.test", scripts: RequestScripts(preRequest: "pm.variables.set('a', 1);", postResponse: "pm.test('ok', () => {});\n// done"))
        let folder = RequestFolder(name: "F", requests: [request], scripts: RequestScripts(preRequest: "console.log('folder');"))
        let collection = RequestCollection(name: "C", folders: [folder], scripts: RequestScripts(postResponse: "console.log('collection');"))

        let imported = try PostmanImporter.importCollection(from: PostmanExporter.exportCollection(collection))
        #expect(imported.scripts == collection.scripts)
        #expect(imported.folders.first?.scripts == folder.scripts)
        #expect(imported.folders.first?.requests.first?.scripts == request.scripts)
    }

    @Test("Postman events given as one string or several blocks are imported")
    func postmanEventShapes() {
        let scripts = PostmanImporter.parseScripts([
            ["listen": "test", "script": ["exec": "a();"]],
            ["listen": "test", "script": ["exec": ["b();"]]],
            ["listen": "prerequest", "disabled": true, "script": ["exec": ["skip();"]]],
        ])
        #expect(scripts == RequestScripts(preRequest: "", postResponse: "a();\n\nb();"))
    }

    @Test("requests saved before scripts existed still load")
    func decodesLegacyRequest() throws {
        let request = APIRequest(name: "Old", url: "https://x.test")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var json = try #require(JSONSerialization.jsonObject(with: encoder.encode(request)) as? [String: Any])
        json.removeValue(forKey: "scripts")
        var collection = try #require(JSONSerialization.jsonObject(with: encoder.encode(RequestCollection(name: "C", folders: [RequestFolder(name: "F")]))) as? [String: Any])
        collection.removeValue(forKey: "scripts")
        collection["requests"] = [json]

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(RequestCollection.self, from: JSONSerialization.data(withJSONObject: collection))
        #expect(decoded.requests.first?.name == "Old")
        #expect(decoded.requests.first?.scripts == RequestScripts())
        #expect(decoded.scripts.isEmpty)
    }
}
