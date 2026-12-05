import Foundation
import Testing
@testable import DiptychCore

/// Marp slides (issue #4): the slide-size message and the standalone HTML deck.
@Suite struct ExportSlideDeckTests {
    @Test func slideSizeMessage() {
        let deck = SlideSizeMessage(body: ["type": "slide-size", "width": NSNumber(value: 1280), "height": NSNumber(value: 720)] as [String: Any])
        #expect(deck == .deck(SlideSize(width: 1280, height: 720)!))
        #expect(deck?.size?.pageSize.width == 960)
        #expect(deck?.size?.pageSize.height == 540)
        #expect(SlideSizeMessage(body: ["type": "slide-size"]) == .notDeck)
        #expect(SlideSizeMessage(body: ["type": "slide-size", "width": NSNumber(value: 0), "height": NSNumber(value: 720)] as [String: Any]) == .notDeck)
        #expect(SlideSizeMessage(body: ["type": "rendered"]) == nil)
        #expect(SlideSizeMessage(body: "slide-size") == nil)
    }

    @Test func slideSizeRejectsBadValues() {
        #expect(SlideSize(width: 0, height: 720) == nil)
        #expect(SlideSize(width: -1, height: 720) == nil)
        #expect(SlideSize(width: .infinity, height: 720) == nil)
        #expect(SlideSize(width: 960, height: 720) != nil)
    }

    @Test func structure() {
        let html = SlideDeckExport(title: "Talk", slidesHTML: "<div class=\"marpit\"><svg data-marpit-svg=\"\"></svg></div>",
                                   css: "div.marpit > svg { color: red }", runtimeJS: "!function(){}();",
                                   slideSize: SlideSize(width: 1280, height: 720)).render()
        #expect(html.hasPrefix("<!DOCTYPE html>"))
        #expect(html.contains("<title>Talk</title>"))
        #expect(html.contains("<style data-source=\"marp\">\ndiv.marpit > svg { color: red }\n</style>"))
        #expect(html.contains("@page { size: 1280px 720px; margin: 0; }"))
        #expect(html.contains("<div class=\"marpit\"><svg data-marpit-svg=\"\"></svg></div>"))
        #expect(html.contains("<script data-source=\"marp-browser\">\n!function(){}();\n</script>"))
        // No Diptych style: the slides are styled by Marp alone.
        #expect(!html.contains("markdown-body"))
        // The runtime comes after the slides it works on.
        #expect(html.range(of: "<div class=\"marpit\">")!.lowerBound < html.range(of: "<script")!.lowerBound)
        #expect(html.hasSuffix("</html>\n"))
    }

    @Test func noSizeNoPageRule() {
        let html = SlideDeckExport(title: "t", slidesHTML: "", css: "", runtimeJS: "").render()
        #expect(!html.contains("@page"))
        #expect(!html.contains("<script"))
    }

    @Test func contentCannotBreakOut() {
        let html = SlideDeckExport(title: "</title><script>alert(1)</script>", slidesHTML: "",
                                   css: "a{}</style><b>not markup</b>",
                                   runtimeJS: "var s = '</script><script>alert(3)</script>';").render()
        #expect(html.components(separatedBy: "</style>").count - 1 == 2)
        #expect(html.components(separatedBy: "</script>").count - 1 == 1)
        #expect(html.contains("<title>&lt;/title&gt;&lt;script&gt;alert(1)&lt;/script&gt;</title>"))
    }
}
