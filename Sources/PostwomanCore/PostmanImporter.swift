import Foundation

public enum PostmanImportError: Error, LocalizedError, Sendable {
    case invalidJSON
    case unsupportedFormat

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "File is not valid JSON."
        case .unsupportedFormat:
            return "Not a recognized Postman Collection (v2.0/v2.1) or Environment JSON."
        }
    }
}

public enum PostmanImporter {
    public static func importCollection(from data: Data) throws -> RequestCollection {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PostmanImportError.invalidJSON
        }
        guard let info = root["info"] as? [String: Any],
              let items = root["item"] as? [[String: Any]] else {
            throw PostmanImportError.unsupportedFormat
        }

        let name = (info["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var collection = RequestCollection(name: (name?.isEmpty == false) ? name! : "Imported Collection")
        collection.scripts = parseScripts(root["event"])

        for item in items {
            parseItem(item, intoRequests: &collection.requests, folders: &collection.folders)
        }
        return collection
    }

    public static func importEnvironment(from data: Data) throws -> APIEnvironment {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PostmanImportError.invalidJSON
        }
        guard let name = root["name"] as? String,
              let values = root["values"] as? [[String: Any]] else {
            throw PostmanImportError.unsupportedFormat
        }

        let variables: [EnvironmentVariable] = values.compactMap { entry in
            guard let key = entry["key"] as? String else { return nil }
            let value = entry["value"] as? String ?? ""
            let enabled = entry["enabled"] as? Bool ?? true
            let type = entry["type"] as? String ?? "default"
            return EnvironmentVariable(
                key: key,
                value: value,
                isSecret: type == "secret",
                isEnabled: enabled
            )
        }

        return APIEnvironment(name: name, variables: variables)
    }

    private static func parseItem(
        _ item: [String: Any],
        intoRequests requests: inout [APIRequest],
        folders: inout [RequestFolder]
    ) {
        let name = (item["name"] as? String) ?? "Untitled"

        if let subItems = item["item"] as? [[String: Any]] {
            var folder = RequestFolder(name: name, scripts: parseScripts(item["event"]))
            for sub in subItems {
                parseItem(sub, intoRequests: &folder.requests, folders: &folder.folders)
            }
            folders.append(folder)
            return
        }

        if let reqDict = item["request"] as? [String: Any] {
            var req = parseRequest(name: name, dict: reqDict)
            req.scripts = parseScripts(item["event"])
            requests.append(req)
        }
    }

    /// Postman keeps scripts as `event: [{listen: "prerequest" | "test", script: {exec: [lines]}}]`.
    static func parseScripts(_ value: Any?) -> RequestScripts {
        var scripts = RequestScripts()
        for case let event as [String: Any] in value as? [Any] ?? [] {
            guard let listen = event["listen"] as? String,
                  let phase = ScriptPhase(rawValue: listen),
                  event["disabled"] as? Bool != true,
                  let script = event["script"] as? [String: Any] else { continue }
            let code: String
            if let lines = script["exec"] as? [String] {
                code = lines.joined(separator: "\n")
            } else {
                code = script["exec"] as? String ?? ""
            }
            guard RequestScripts.hasCode(code) else { continue }
            let existing = scripts.code(for: phase)
            scripts.setCode(existing.isEmpty ? code : existing + "\n\n" + code, for: phase)
        }
        return scripts
    }

    private static func parseRequest(name: String, dict: [String: Any]) -> APIRequest {
        let methodStr = (dict["method"] as? String ?? "GET").uppercased()
        let method = HTTPMethod(rawValue: methodStr) ?? .get

        var baseURL = ""
        var queryParams: [KeyValuePair] = []

        if let urlStr = dict["url"] as? String {
            let split = URLBuilder.splitBaseURLAndQueryParams(from: urlStr)
            baseURL = split.baseURL
            queryParams = split.params
        } else if let urlObj = dict["url"] as? [String: Any] {
            if let raw = urlObj["raw"] as? String {
                let split = URLBuilder.splitBaseURLAndQueryParams(from: raw)
                baseURL = split.baseURL
                if let queryArr = urlObj["query"] as? [[String: Any]] {
                    queryParams = queryArr.compactMap { q in
                        guard let k = q["key"] as? String else { return nil }
                        let v = q["value"] as? String ?? ""
                        let disabled = q["disabled"] as? Bool ?? false
                        return KeyValuePair(key: k, value: v, isEnabled: !disabled)
                    }
                } else {
                    queryParams = split.params
                }
            }
        }

        var headers: [KeyValuePair] = []
        if let headerArr = dict["header"] as? [[String: Any]] {
            headers = headerArr.compactMap { h in
                guard let k = h["key"] as? String else { return nil }
                let v = h["value"] as? String ?? ""
                let disabled = h["disabled"] as? Bool ?? false
                return KeyValuePair(key: k, value: v, isEnabled: !disabled)
            }
        }

        var body = RequestBody()
        if let bodyDict = dict["body"] as? [String: Any],
           let mode = bodyDict["mode"] as? String {
            switch mode {
            case "raw":
                let rawText = bodyDict["raw"] as? String ?? ""
                let options = (bodyDict["options"] as? [String: Any])?["raw"] as? [String: Any]
                let lang = (options?["language"] as? String ?? "").lowercased()
                if lang == "json" || JSONFormatter.validate(rawText) == nil {
                    body.type = .json
                    body.rawText = rawText
                } else {
                    body.type = .raw
                    body.rawText = rawText
                }
            case "urlencoded":
                body.type = .urlEncoded
                if let arr = bodyDict["urlencoded"] as? [[String: Any]] {
                    body.formFields = arr.compactMap { f in
                        guard let k = f["key"] as? String else { return nil }
                        let v = f["value"] as? String ?? ""
                        let disabled = f["disabled"] as? Bool ?? false
                        return KeyValuePair(key: k, value: v, isEnabled: !disabled)
                    }
                }
            case "formdata":
                body.type = .multipart
                if let arr = bodyDict["formdata"] as? [[String: Any]] {
                    body.multipartFields = arr.compactMap { f in
                        guard let k = f["key"] as? String else { return nil }
                        let typeStr = f["type"] as? String ?? "text"
                        let disabled = f["disabled"] as? Bool ?? false
                        if typeStr == "file" {
                            let src = f["src"] as? String ?? ""
                            return MultipartField(key: k, value: src, kind: .file, isEnabled: !disabled)
                        } else {
                            let v = f["value"] as? String ?? ""
                            return MultipartField(key: k, value: v, kind: .text, isEnabled: !disabled)
                        }
                    }
                }
            default:
                break
            }
        }

        var auth = AuthConfig()
        if let authDict = dict["auth"] as? [String: Any],
           let type = authDict["type"] as? String {
            switch type {
            case "bearer":
                auth.type = .bearer
                if let arr = authDict["bearer"] as? [[String: Any]] {
                    auth.bearerToken = arr.first(where: { ($0["key"] as? String) == "token" })?["value"] as? String ?? ""
                }
            case "basic":
                auth.type = .basic
                if let arr = authDict["basic"] as? [[String: Any]] {
                    auth.basicUsername = arr.first(where: { ($0["key"] as? String) == "username" })?["value"] as? String ?? ""
                    auth.basicPassword = arr.first(where: { ($0["key"] as? String) == "password" })?["value"] as? String ?? ""
                }
            case "apikey":
                auth.type = .apiKey
                if let arr = authDict["apikey"] as? [[String: Any]] {
                    auth.apiKeyName = arr.first(where: { ($0["key"] as? String) == "key" })?["value"] as? String ?? "X-API-Key"
                    auth.apiKeyValue = arr.first(where: { ($0["key"] as? String) == "value" })?["value"] as? String ?? ""
                    let loc = arr.first(where: { ($0["key"] as? String) == "in" })?["value"] as? String ?? "header"
                    auth.apiKeyLocation = loc == "query" ? .queryParam : .header
                }
            default:
                break
            }
        }

        return APIRequest(
            name: name,
            method: method,
            url: baseURL,
            queryParams: queryParams,
            headers: headers,
            body: body,
            auth: auth
        )
    }
}
