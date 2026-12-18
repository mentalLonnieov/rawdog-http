import Foundation

public struct VariableResolutionResult: Equatable, Sendable {
    public let resolved: String
    public let unresolvedNames: [String]

    public init(resolved: String, unresolvedNames: [String]) {
        self.resolved = resolved
        self.unresolvedNames = unresolvedNames
    }
}

/// A `{{name}}` occurrence inside a string (ranges are UTF-16 / `NSString` based).
public struct VariableToken: Equatable, Sendable {
    public let name: String
    /// Range of the whole token including the braces.
    public let range: NSRange

    public init(name: String, range: NSRange) {
        self.name = name
        self.range = range
    }
}

public enum VariableResolver {
    private static let pattern = #"\{\{([a-zA-Z0-9_.-]+)\}\}"#
    // Compiled once; NSRegularExpression is immutable and thread-safe.
    private static let regex = try? NSRegularExpression(pattern: pattern)

    /// All `{{name}}` tokens in `input`, in order of appearance.
    public static func tokens(in input: String) -> [VariableToken] {
        guard input.contains("{{"), let regex else { return [] }
        let nsInput = input as NSString
        return regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length)).map {
            VariableToken(name: nsInput.substring(with: $0.range(at: 1)), range: $0.range(at: 0))
        }
    }

    public static func resolve(_ input: String, variables: [String: String]) -> String {
        guard !variables.isEmpty else { return input }
        return resolveDetailed(input, variables: variables).resolved
    }

    public static func resolveDetailed(_ input: String, variables: [String: String]) -> VariableResolutionResult {
        guard input.contains("{{") else {
            return VariableResolutionResult(resolved: input, unresolvedNames: [])
        }
        guard let regex else {
            return VariableResolutionResult(resolved: input, unresolvedNames: [])
        }

        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else {
            return VariableResolutionResult(resolved: input, unresolvedNames: [])
        }

        var output = ""
        var currentIndex = 0
        var unresolved: [String] = []
        var seenUnresolved: Set<String> = []

        for match in matches {
            let fullRange = match.range(at: 0)
            let nameRange = match.range(at: 1)

            if fullRange.location > currentIndex {
                output += nsInput.substring(with: NSRange(location: currentIndex, length: fullRange.location - currentIndex))
            }

            let varName = nsInput.substring(with: nameRange)
            if let value = variables[varName] {
                output += value
            } else {
                output += nsInput.substring(with: fullRange)
                if seenUnresolved.insert(varName).inserted {
                    unresolved.append(varName)
                }
            }

            currentIndex = fullRange.location + fullRange.length
        }

        if currentIndex < nsInput.length {
            output += nsInput.substring(from: currentIndex)
        }

        return VariableResolutionResult(resolved: output, unresolvedNames: unresolved)
    }

    public static func extractVariableNames(from input: String) -> [String] {
        guard input.contains("{{"), let regex else { return [] }
        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        var seen: Set<String> = []
        return matches.compactMap { match in
            let name = nsInput.substring(with: match.range(at: 1))
            return seen.insert(name).inserted ? name : nil
        }
    }
}
