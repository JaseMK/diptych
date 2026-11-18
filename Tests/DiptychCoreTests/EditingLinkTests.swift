import Foundation
import Testing
@testable import DiptychCore

private func applied(_ edit: TextEdit, to text: String) -> (text: String, selection: NSRange) {
    ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection)
}

/// The text with `|` marking a collapsed selection.
private func caretString(_ text: String, _ sel: NSRange) -> String {
    precondition(sel.length == 0)
    let ns = text as NSString
    return ns.substring(to: sel.location) + "|" + ns.substring(from: sel.location)
}

// MARK: - URL detection

@Test func urlDetectionAcceptsSingleHTTPAndMailto() {
    #expect(LinkEditing.url(from: "https://example.com") == "https://example.com")
    #expect(LinkEditing.url(from: "  http://a.b/c?d=e#f\n") == "http://a.b/c?d=e#f")
    #expect(LinkEditing.url(from: "HTTPS://Example.com") == "HTTPS://Example.com")
    #expect(LinkEditing.url(from: "mailto:a@b.co") == "mailto:a@b.co")
}

@Test func urlDetectionRejectsEverythingElse() {
    #expect(LinkEditing.url(from: nil) == nil)
    #expect(LinkEditing.url(from: "") == nil)
    #expect(LinkEditing.url(from: "example.com") == nil)
    #expect(LinkEditing.url(from: "ftp://example.com") == nil)
    #expect(LinkEditing.url(from: "https://") == nil)
    #expect(LinkEditing.url(from: "https:///x") == nil)
    #expect(LinkEditing.url(from: "mailto:") == nil)
    #expect(LinkEditing.url(from: "https://a.com and more") == nil)
    #expect(LinkEditing.url(from: "https://a.com\nhttps://b.com") == nil)
    #expect(LinkEditing.url(from: "see https://a.com") == nil)
}

@Test func destinationWrapsUnbalancedParentheses() {
    #expect(LinkEditing.destination(for: "https://a.com/x_(y)") == "https://a.com/x_(y)")
    #expect(LinkEditing.destination(for: "https://a.com/x)") == "<https://a.com/x)>")
    #expect(LinkEditing.destination(for: "https://a.com/(x") == "<https://a.com/(x>")
}

// MARK: - ⌘K

@Test func linkOverSelectedURLPutsCursorInBrackets() {
    let text = "see https://example.com now"
    let edit = LinkEditing.insertLink(in: text, selection: NSRange(location: 4, length: 19), pasteboard: "https://other.com")
    let (out, sel) = applied(edit, to: text)
    #expect(out == "see [](https://example.com) now")
    #expect(caretString(out, sel) == "see [|](https://example.com) now")
}

@Test func linkTakesURLFromPasteboard() {
    let text = "read the docs here"
    let edit = LinkEditing.insertLink(in: text, selection: NSRange(location: 9, length: 4), pasteboard: " https://docs.dev/x \n")
    let (out, sel) = applied(edit, to: text)
    #expect(out == "read the [docs](https://docs.dev/x) here")
    #expect(caretString(out, sel) == "read the [docs](https://docs.dev/x)| here")
}

@Test func linkWithoutURLPutsCursorInParentheses() {
    let text = "read the docs here"
    for clip in [nil, "", "not a url", "two words https://a.com"] as [String?] {
        let edit = LinkEditing.insertLink(in: text, selection: NSRange(location: 9, length: 4), pasteboard: clip)
        let (out, sel) = applied(edit, to: text)
        #expect(out == "read the [docs]() here")
        #expect(caretString(out, sel) == "read the [docs](|) here")
    }
}

@Test func linkWithEmptySelection() {
    let none = LinkEditing.insertLink(in: "ab", selection: NSRange(location: 1, length: 0), pasteboard: nil)
    let (a, aSel) = applied(none, to: "ab")
    #expect(a == "a[]()b")
    #expect(caretString(a, aSel) == "a[|]()b")

    let withURL = LinkEditing.insertLink(in: "ab", selection: NSRange(location: 2, length: 0), pasteboard: "https://x.io")
    let (b, bSel) = applied(withURL, to: "ab")
    #expect(b == "ab[](https://x.io)")
    #expect(caretString(b, bSel) == "ab[|](https://x.io)")
}

@Test func linkClampsAnOutOfRangeSelection() {
    let edit = LinkEditing.insertLink(in: "ab", selection: NSRange(location: 10, length: 5), pasteboard: nil)
    #expect(applied(edit, to: "ab").text == "ab[]()")
}

@Test func linkHandlesEmojiSelections() {
    let text = "a 😀 b"
    let edit = LinkEditing.insertLink(in: text, selection: NSRange(location: 2, length: 2), pasteboard: nil)
    let (out, sel) = applied(edit, to: text)
    #expect(out == "a [😀]() b")
    #expect(sel == NSRange(location: 2 + 1 + 2 + 2, length: 0))
}

// MARK: - Paste a URL over a selection

@Test func pastingURLOverSelectionMakesLink() {
    let text = "go to the site today"
    let edit = LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 10, length: 4), pasted: "https://example.com/a")
    let (out, sel) = applied(try! #require(edit), to: text)
    #expect(out == "go to the [site](https://example.com/a) today")
    #expect(caretString(out, sel) == "go to the [site](https://example.com/a)| today")
}

@Test func pastingURLWithoutSelectionIsNotALink() {
    #expect(LinkEditing.linkOverSelection(in: "abc", selection: NSRange(location: 1, length: 0), pasted: "https://a.com") == nil)
}

@Test func pastingNonURLIsNotALink() {
    #expect(LinkEditing.linkOverSelection(in: "abc def", selection: NSRange(location: 0, length: 3), pasted: "just text") == nil)
    #expect(LinkEditing.linkOverSelection(in: "abc def", selection: NSRange(location: 0, length: 3), pasted: "https://a.com\nhttps://b.com") == nil)
    #expect(LinkEditing.linkOverSelection(in: "abc def", selection: NSRange(location: 0, length: 3), pasted: "ftp://a.com") == nil)
}

@Test func pastingURLOverURLReplacesIt() {
    let text = "https://old.example.com"
    #expect(LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 0, length: 23), pasted: "https://new.example.com") == nil)
}

@Test func pastingURLOverMultiLineSelectionIsNotALink() {
    let text = "one\ntwo"
    #expect(LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 0, length: 7), pasted: "https://a.com") == nil)
}

@Test func pastingURLInsideInlineCodeIsNotALink() {
    let text = "run `make build` now"
    // "make" inside the code span
    #expect(LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 5, length: 4), pasted: "https://a.com") == nil)
    // selection that ends inside the span
    #expect(LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 0, length: 8), pasted: "https://a.com") == nil)
    // "now" after the span is fine
    #expect(LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 17, length: 3), pasted: "https://a.com") != nil)
    // the whole span, backticks included, is fine
    let edit = LinkEditing.linkOverSelection(in: text, selection: NSRange(location: 4, length: 12), pasted: "https://a.com")
    #expect(applied(try! #require(edit), to: text).text == "run [`make build`](https://a.com) now")
}

@Test func inlineCodeSpansRespectBacktickRunsAndEscapes() {
    func inside(_ text: String, _ loc: Int, _ len: Int) -> Bool {
        LinkEditing.isInsideInlineCode(in: text, selection: NSRange(location: loc, length: len))
    }
    #expect(inside("a ``x ` y`` b", 6, 1))          // double-backtick span containing a backtick
    #expect(!inside("a `unclosed b", 5, 3))         // no closing backtick: not code
    #expect(!inside("a \\`x` b", 4, 1))            // escaped opening backtick
    #expect(!inside("`a`\nplain `b`", 5, 3))        // only the selection's own line counts
}

// MARK: - Image naming and paths

@Test func pastedImageNameFollowsThePlan() {
    var parts = DateComponents()
    parts.year = 2026; parts.month = 11; parts.day = 18; parts.hour = 9; parts.minute = 5; parts.second = 7
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let date = calendar.date(from: parts)!
    #expect(ImageAssets.pastedImageName(documentName: "Notes", date: date, timeZone: TimeZone(identifier: "UTC")!)
            == "Notes-image-20261118-090507.png")
    #expect(ImageAssets.pastedImageName(documentName: "my doc", date: date, fileExtension: "jpg", timeZone: TimeZone(identifier: "UTC")!)
            == "my doc-image-20261118-090507.jpg")
    #expect(ImageAssets.pastedImageName(documentName: "", date: date, timeZone: TimeZone(identifier: "UTC")!)
            == "image-image-20261118-090507.png")
}

@Test func uniqueNameAddsCounterBeforeTheExtension() {
    #expect(ImageAssets.uniqueName("a.png") { _ in false } == "a.png")
    #expect(ImageAssets.uniqueName("a.png") { $0 == "a.png" } == "a-2.png")
    #expect(ImageAssets.uniqueName("a.png") { ["a.png", "a-2.png", "a-3.png"].contains($0) } == "a-4.png")
    #expect(ImageAssets.uniqueName("my pic.tar.gz") { $0 == "my pic.tar.gz" } == "my pic.tar-2.gz")
    #expect(ImageAssets.uniqueName("noext") { $0 == "noext" } == "noext-2")
}

@Test func relativePathsAreComputedFromTheDocumentFolder() {
    let folder = URL(fileURLWithPath: "/Users/me/Docs")
    #expect(ImageAssets.relativePath(from: folder, to: URL(fileURLWithPath: "/Users/me/Docs/a.png")) == "a.png")
    #expect(ImageAssets.relativePath(from: folder, to: URL(fileURLWithPath: "/Users/me/Docs/img/sub dir/a b.png")) == "img/sub dir/a b.png")
    #expect(ImageAssets.relativePath(from: folder, to: URL(fileURLWithPath: "/Users/me/Pictures/a.png")) == "../Pictures/a.png")
    #expect(ImageAssets.relativePath(from: folder, to: URL(fileURLWithPath: "/tmp/a.png")) == "../../../tmp/a.png")
}

@Test func destinationsEscapeSpacesAndSpecials() {
    #expect(ImageAssets.escapeDestination("my pics/a b.png") == "my%20pics/a%20b.png")
    #expect(ImageAssets.escapeDestination("a (1).png") == "a%20%281%29.png")
    #expect(ImageAssets.escapeDestination("100%.png") == "100%25.png")
    #expect(ImageAssets.imageMarkdown(relativePath: "My Doc-image-1.png") == "![](My%20Doc-image-1.png)")
    #expect(ImageAssets.linkMarkdown(name: "spec [v2].pdf", relativePath: "docs/spec [v2].pdf") == "[spec \\[v2\\].pdf](docs/spec%20[v2].pdf)")
}

@Test func imageFileDetectionUsesTheExtension() {
    #expect(ImageAssets.isImageFile(URL(fileURLWithPath: "/a/b.PNG")))
    #expect(ImageAssets.isImageFile(URL(fileURLWithPath: "/a/b.jpeg")))
    #expect(ImageAssets.isImageFile(URL(fileURLWithPath: "/a/b.svg")))
    #expect(!ImageAssets.isImageFile(URL(fileURLWithPath: "/a/b.pdf")))
    #expect(!ImageAssets.isImageFile(URL(fileURLWithPath: "/a/png")))
}
