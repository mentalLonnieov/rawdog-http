import AppKit
import RawdogCore
import Testing
@testable import RawdogApp

@MainActor
struct DynamicVariableEditorTests {
    @Test func highlightsBuiltInsWithoutAnEnvironment() {
        let storage = NSMutableAttributedString(string: "{{$randomUUID}} {{$randomInt(100, 700)}} {{$randomInt(700, 100)}} {{$unknown}} {{randomUUID}}")
        VariableHighlighter.apply(to: storage, context: VariableContext(), isDark: false)

        let tokens = VariableResolver.tokens(in: storage.string)
        let resolved = tokens.map { token in
            (storage.attribute(.variableResolved, at: token.range.location, effectiveRange: nil) as? NSNumber)?.boolValue
        }
        #expect(resolved == [true, true, false, false, false])
    }

    @Test func hoverDescribesBuiltInsAndShowsEnvironmentOverridesNormally() {
        let builtIn = VariablePopoverModel(name: "$randomUUID", context: VariableContext())
        #expect(builtIn.isResolved)
        #expect(builtIn.dynamicVariable == .randomUUID)

        let ranged = VariablePopoverModel(name: "$randomInt(100, 700)", context: VariableContext())
        #expect(ranged.dynamicVariable?.description == "A random integer from 100 to 700, inclusive.")

        let environment = APIEnvironment(name: "Local", variables: [
            EnvironmentVariable(key: "$randomUUID", value: "fixed", isSecret: true)
        ])
        let override = VariablePopoverModel(name: "$randomUUID", context: VariableContext(environment: environment))
        #expect(override.isResolved)
        #expect(override.dynamicVariable == nil)
        #expect(override.value == "fixed")
        #expect(override.isSecret)
    }
}
