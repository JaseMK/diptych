import Foundation
import Testing
@testable import DiptychCore

@Suite struct SchemeURLLinkPolicyTests {
    let folder = URL(fileURLWithPath: "/Users/me/Notes", isDirectory: true)

    func classify(_ s: String, link: Bool = true, folder: URL? = URL(fileURLWithPath: "/Users/me/Notes", isDirectory: true)) -> LinkAction {
        LinkPolicy.classify(URL(string: s), isLinkActivation: link, documentFolder: folder)
    }

    @Test func externalLinksOpenInDefaultApp() {
        #expect(classify("https://example.com/a?b=1#c") == .openExternally(URL(string: "https://example.com/a?b=1#c")!))
        #expect(classify("http://example.com") == .openExternally(URL(string: "http://example.com")!))
        #expect(classify("mailto:me@example.com") == .openExternally(URL(string: "mailto:me@example.com")!))
        // Not user-initiated: never navigate away.
        #expect(classify("https://example.com", link: false) == .cancel)
    }

    @Test func appPageLoadIsAllowed() {
        #expect(classify("diptych://app/index.html", link: false) == .allow)
        #expect(classify("diptych://app/foo.html", link: false) == .cancel)
        #expect(classify("diptych://app/index.html", link: true) == .cancel)
    }

    @Test func anchors() {
        #expect(classify("diptych://doc/#section-1") == .scrollToAnchor("section-1"))
        #expect(classify("diptych://app/index.html#section-1") == .scrollToAnchor("section-1"))
        #expect(classify("diptych://doc/#caf%C3%A9") == .scrollToAnchor("café"))
        #expect(classify("diptych://doc/#fn1") == .scrollToAnchor("fn1"))
        #expect(classify("diptych://doc/") == .cancel)
        #expect(classify("diptych://doc/#") == .cancel)
    }

    @Test func linksToOtherMarkdownFiles() {
        #expect(classify("diptych://doc/other.md") == .openDocument(URL(fileURLWithPath: "/Users/me/Notes/other.md")))
        #expect(classify("diptych://doc/sub%20dir/Other%20Note.markdown#top")
                == .openDocument(URL(fileURLWithPath: "/Users/me/Notes/sub dir/Other Note.markdown")))
        #expect(classify("diptych://file/Users/me/x.md") == .openDocument(URL(fileURLWithPath: "/Users/me/x.md")))
        #expect(classify("file:///Users/me/x.md") == .openDocument(URL(fileURLWithPath: "/Users/me/x.md")))
        // Untitled document: relative links cannot be resolved.
        #expect(classify("diptych://doc/other.md", folder: nil) == .cancel)
        // Programmatic navigation never opens documents.
        #expect(classify("diptych://doc/other.md", link: false) == .cancel)
    }

    @Test func everythingElseIsCancelled() {
        #expect(classify("diptych://doc/image.png") == .cancel)
        #expect(classify("diptych://doc/archive.zip") == .cancel)
        #expect(classify("file:///Users/me/x.pdf") == .cancel)
        #expect(classify("javascript:alert(1)") == .cancel)
        #expect(classify("data:text/html,<b>x</b>") == .cancel)
        #expect(classify("ftp://example.com/x") == .cancel)
        #expect(classify("about:blank") == .cancel)
        #expect(classify("diptych://unknown/x.md") == .cancel)
        #expect(LinkPolicy.classify(nil, isLinkActivation: true, documentFolder: nil) == .cancel)
    }
}
