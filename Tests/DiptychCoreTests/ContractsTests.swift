import Foundation
import Testing
@testable import DiptychCore

@Test func decodesPreviewMessages() {
    #expect(PreviewMessage(body: ["type": "ready"]) == .ready)
    #expect(PreviewMessage(body: ["type": "rendered"]) == .rendered)
    #expect(PreviewMessage(body: ["type": "scroll", "line": NSNumber(value: 12.5)]) == .scroll(SourcePosition(line: 12.5)))
    #expect(PreviewMessage(body: ["type": "bogus"]) == nil)
    #expect(PreviewMessage(body: "nope") == nil)
}

@Test func sourcePositionClampsNegative() {
    #expect(SourcePosition(line: -3).line == 0)
}
