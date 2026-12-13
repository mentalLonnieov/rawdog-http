import Foundation

public enum PostmanExporter {
    public static let collectionV21Schema = "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"

    /// Exports a `RequestCollection` to Postman Collection v2.1 JSON data.
    public static func exportCollection(_ collection: RequestCollection) throws -> Data {
        var items: [[String: Any]] = []
        for folder in collection.folders {
            items.append(serializeFolder(folder))
        }
        for request in collection.requests {
            items.append(serializeRequestItem(request))
        }

        var root: [String: Any] = [
            "info": [
                "_postman_id": collection.id.uuidString,
                "name": collection.name,
                "schema": collectionV21Schema
            ],
            "item": items
        ]
        if let events = serializeScripts(collection.scripts) {
            root["event"] = events
        }

        return try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func serializeFolder(_ folder: RequestFolder) -> [String: Any] {
        var subItems: [[String: Any]] = []
        for sub in folder.folders {
            subItems.append(serializeFolder(sub))
        }
        for req in folder.requests {
            subItems.append(serializeRequestItem(req))
        }
        var item: [String: Any] = [
            "name": folder.name,
            "item": subItems
        ]
        if let events = serializeScripts(folder.scripts) {
            item["event"] = events
        }
        return item
    }

    /// Postman's `event` array, or nil when there are no scripts.
    static func serializeScripts(_ scripts: RequestScripts) -> [[String: Any]]? {
        let events: [[String: Any]] = ScriptPhase.allCases.compactMap { phase in
            let code = scripts.code(for: phase)
            guard RequestScripts.hasCode(code) else { return nil }
            return [
                "listen": phase.rawValue,
                "script": [
                    "type": "text/javascript",
                    "exec": code.components(separatedBy: "\n")
                ]
            ]
        }
        return events.isEmpty ? nil : events
    }

    private static func serializeRequestItem(_ request: APIRequest) -> [String: Any] {
        var reqDict: [String: Any] = [
            "method": request.method.rawValue,
            "url": serializeURL(request.url, queryParams: request.queryParams),
            "header": request.headers.map { header -> [String: Any] in
                var entry: [String: Any] = [
                    "key": header.key,
                    "value": header.value
                ]
                if !header.isEnabled {
                    entry["disabled"] = true
                }
                return entry
            }
        ]

        if let bodyDict = serializeBody(request.body) {
            reqDict["body"] = bodyDict
        }

        if let authDict = serializeAuth(request.auth) {
            reqDict["auth"] = authDict
        }

        var item: [String: Any] = [
            "name": request.name,
            "request": reqDict
        ]
        if let events = serializeScripts(request.scripts) {
            item["event"] = events
        }
        return item
    }

    private static func serializeURL(_ baseURL: String, queryParams: [KeyValuePair]) -> [String: Any] {
        let enabledParams = queryParams.filter { $0.isEnabled && !$0.key.isEmpty }
        let rawURL: String
        if enabledParams.isEmpty {
            rawURL = baseURL
        } else {
            let querySuffix = enabledParams.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
            let separator = baseURL.contains("?") ? "&" : "?"
            rawURL = "\(baseURL)\(separator)\(querySuffix)"
        }

        var urlObj: [String: Any] = ["raw": rawURL]
        if !queryParams.isEmpty {
            urlObj["query"] = queryParams.map { param -> [String: Any] in
                var q: [String: Any] = [
                    "key": param.key,
                    "value": param.value
                ]
                if !param.isEnabled {
                    q["disabled"] = true
                }
                return q
            }
        }
        return urlObj
    }

    private static func serializeBody(_ body: RequestBody) -> [String: Any]? {
        switch body.type {
        case .none:
            return nil

        case .json:
            return [
                "mode": "raw",
                "raw": body.rawText,
                "options": [
                    "raw": ["language": "json"]
                ]
            ]

        case .raw:
            return [
                "mode": "raw",
                "raw": body.rawText,
                "options": [
                    "raw": ["language": "text"]
                ]
            ]

        case .urlEncoded:
            let fields: [[String: Any]] = body.formFields.map { field in
                var f: [String: Any] = [
                    "key": field.key,
                    "value": field.value,
                    "type": "text"
                ]
                if !field.isEnabled {
                    f["disabled"] = true
                }
                return f
            }
            return [
                "mode": "urlencoded",
                "urlencoded": fields
            ]

        case .multipart:
            let fields: [[String: Any]] = body.multipartFields.map { field in
                var f: [String: Any] = [
                    "key": field.key,
                    "type": field.kind == .file ? "file" : "text"
                ]
                if field.kind == .file {
                    f["src"] = field.value
                } else {
                    f["value"] = field.value
                }
                if !field.isEnabled {
                    f["disabled"] = true
                }
                return f
            }
            return [
                "mode": "formdata",
                "formdata": fields
            ]
        }
    }

    private static func serializeAuth(_ auth: AuthConfig) -> [String: Any]? {
        switch auth.type {
        case .none:
            return nil

        case .bearer:
            return [
                "type": "bearer",
                "bearer": [
                    ["key": "token", "value": auth.bearerToken, "type": "string"]
                ]
            ]

        case .basic:
            return [
                "type": "basic",
                "basic": [
                    ["key": "username", "value": auth.basicUsername, "type": "string"],
                    ["key": "password", "value": auth.basicPassword, "type": "string"]
                ]
            ]

        case .apiKey:
            return [
                "type": "apikey",
                "apikey": [
                    ["key": "key", "value": auth.apiKeyName, "type": "string"],
                    ["key": "value", "value": auth.apiKeyValue, "type": "string"],
                    ["key": "in", "value": auth.apiKeyLocation == .queryParam ? "query" : "header", "type": "string"]
                ]
            ]
        }
    }

    public static func suggestedFilename(for collection: RequestCollection) -> String {
        let invalidChars = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let sanitized = collection.name
            .components(separatedBy: invalidChars)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = sanitized.isEmpty ? "Collection" : sanitized
        return "\(base).postman_collection.json"
    }
}
