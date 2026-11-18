import Foundation
import JavaScriptCore
import Testing
@testable import DiptychCore

@Suite struct SchemeURLJSLiteralTests {
    /// Evaluates the literal in a real JS engine and returns the resulting string.
    func roundTrip(_ text: String) -> String? {
        let context = JSContext()!
        let value = context.evaluateScript(JSLiteral.string(text))
        return context.exception == nil ? value?.toString() : nil
    }

    @Test func roundTripsHostileStrings() {
        let samples = [
            "",
            "plain",
            "say \"hi\" and 'bye'",
            "back\\slash \\\" \\n",
            "line1\nline2\r\nline3\ttab",
            "</script><script>alert(1)</script>",
            "<!-- comment -->",
            "line\u{2028}sep\u{2029}para",
            "emoji 🌍👨‍👩‍👧 café 日本語",
            "nul\u{0}ctl\u{1}\u{1F}\u{7F}",
            "\"); alert(1); (\"",
            "`${1+1}` template",
        ]
        for sample in samples {
            #expect(roundTrip(sample) == sample, "failed for \(sample.debugDescription)")
        }
    }

    @Test func literalIsASingleStringExpression() {
        // An injection attempt must stay inside the string: evaluating yields the string, not side effects.
        let context = JSContext()!
        context.evaluateScript("var hit = false;")
        let value = context.evaluateScript(JSLiteral.string("\"; hit = true; \""))
        #expect(context.exception == nil)
        #expect(value?.isString == true)
        #expect(context.evaluateScript("hit")?.toBool() == false)
    }

    @Test func noRawLineTerminatorsOrAngleBrackets() {
        let literal = JSLiteral.string("a\nb\u{2028}c<d")
        #expect(!literal.contains("\n"))
        #expect(!literal.contains("\u{2028}"))
        #expect(!literal.contains("<"))
    }

    @Test func numbers() {
        #expect(JSLiteral.number(12.5) == "12.5")
        #expect(JSLiteral.number(0) == "0.0")
        #expect(JSLiteral.number(.nan) == "0")
        #expect(JSLiteral.number(.infinity) == "0")
        let context = JSContext()!
        #expect(context.evaluateScript(JSLiteral.number(1e-7))?.toDouble() == 1e-7)
    }
}
