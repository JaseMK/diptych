import Foundation
import Testing
@testable import DiptychCore

@Suite struct SchemeURLTests {
    let root = URL(fileURLWithPath: "/Applications/Diptych.app/Contents/Resources/preview", isDirectory: true)
    let folder = URL(fileURLWithPath: "/Users/me/Notes", isDirectory: true)

    func url(_ s: String) -> URL { URL(string: s)! }

    @Test func appResources() {
        #expect(SchemeURL.resolve(url("diptych://app/index.html"), resourcesRoot: root, documentFolder: nil)?.path
                == root.path + "/index.html")
        #expect(SchemeURL.resolve(url("diptych://app/vendor/markdown-it.min.js"), resourcesRoot: root, documentFolder: nil)?.path
                == root.path + "/vendor/markdown-it.min.js")
        // Query and fragment are ignored.
        #expect(SchemeURL.resolve(url("diptych://app/preview.css?v=3#x"), resourcesRoot: root, documentFolder: nil)?.path
                == root.path + "/preview.css")
        // Bare host maps to the index page.
        #expect(SchemeURL.resolve(url("diptych://app/"), resourcesRoot: root, documentFolder: nil)?.lastPathComponent == "index.html")
        #expect(SchemeURL.resolve(url("diptych://app"), resourcesRoot: root, documentFolder: nil)?.lastPathComponent == "index.html")
    }

    @Test func appRejectsEscapes() {
        #expect(SchemeURL.appResource(path: "/../secret", root: root) == nil)
        #expect(SchemeURL.appResource(path: "/vendor/../../secret", root: root) == nil)
        #expect(SchemeURL.appResource(path: "/..", root: root) == nil)
        #expect(SchemeURL.appResource(path: "/a/..\\b", root: root) == nil)
        #expect(SchemeURL.appResource(path: "/a\0b", root: root) == nil)
        // Percent-encoded traversal arrives decoded via the URL path.
        #expect(SchemeURL.resolve(url("diptych://app/%2e%2e/etc/passwd"), resourcesRoot: root, documentFolder: nil) == nil)
        #expect(SchemeURL.resolve(url("diptych://app/vendor/..%2f..%2fsecret"), resourcesRoot: root, documentFolder: nil) == nil)
        // A single-dot component is harmless.
        #expect(SchemeURL.appResource(path: "/./vendor/x.js", root: root)?.path == root.path + "/vendor/x.js")
    }

    @Test func documentRelative() {
        #expect(SchemeURL.resolve(url("diptych://doc/images/pic.png"), resourcesRoot: root, documentFolder: folder)?.path
                == "/Users/me/Notes/images/pic.png")
        #expect(SchemeURL.resolve(url("diptych://doc/other.md"), resourcesRoot: root, documentFolder: folder)?.path
                == "/Users/me/Notes/other.md")
    }

    @Test func documentUntitledIsNil() {
        #expect(SchemeURL.resolve(url("diptych://doc/pic.png"), resourcesRoot: root, documentFolder: nil) == nil)
    }

    @Test func documentNeverServesFolderItself() {
        #expect(SchemeURL.resolve(url("diptych://doc/"), resourcesRoot: root, documentFolder: folder) == nil)
        #expect(SchemeURL.resolve(url("diptych://doc"), resourcesRoot: root, documentFolder: folder) == nil)
    }

    @Test func documentPercentDecodingAndUnicode() {
        let spaced = SchemeURL.resolve(url("diptych://doc/my%20images/a%20b.png"), resourcesRoot: root, documentFolder: folder)
        #expect(spaced?.path == "/Users/me/Notes/my images/a b.png")
        let unicode = SchemeURL.resolve(url("diptych://doc/%E6%97%A5%E6%9C%AC/caf%C3%A9.png"), resourcesRoot: root, documentFolder: folder)
        #expect(unicode?.path == "/Users/me/Notes/日本/café.png")
        // Plus signs are literal in paths.
        #expect(SchemeURL.resolve(url("diptych://doc/a+b.png"), resourcesRoot: root, documentFolder: folder)?.path == "/Users/me/Notes/a+b.png")
    }

    @Test func documentFolderWithSpaces() {
        let spaced = URL(fileURLWithPath: "/Users/me/My Notes", isDirectory: true)
        #expect(SchemeURL.resolve(url("diptych://doc/p.png"), resourcesRoot: root, documentFolder: spaced)?.path == "/Users/me/My Notes/p.png")
    }

    @Test func documentParentComponents() {
        #expect(SchemeURL.documentResource(path: "/sub/../x.png", folder: folder)?.path == "/Users/me/Notes/x.png")
        #expect(SchemeURL.documentResource(path: "/../x.png", folder: folder)?.path == "/Users/me/x.png")
        #expect(SchemeURL.documentResource(path: "/^^/img/x.png", folder: folder)?.path == "/Users/me/img/x.png")
        #expect(SchemeURL.documentResource(path: "/./x.png", folder: folder)?.path == "/Users/me/Notes/x.png")
        #expect(SchemeURL.documentResource(path: "/a\0b", folder: folder) == nil)
    }

    @Test func absoluteFiles() {
        #expect(SchemeURL.resolve(url("diptych://file/Users/me/pic.png"), resourcesRoot: root, documentFolder: nil)?.path
                == "/Users/me/pic.png")
        #expect(SchemeURL.resolve(url("diptych://file//Users/me/pic.png"), resourcesRoot: root, documentFolder: nil)?.path
                == "/Users/me/pic.png")
        #expect(SchemeURL.resolve(url("diptych://file/Users/me/a%20b/%E2%9C%93.png"), resourcesRoot: root, documentFolder: nil)?.path
                == "/Users/me/a b/✓.png")
        #expect(SchemeURL.resolve(url("diptych://file/"), resourcesRoot: root, documentFolder: nil) == nil)
        #expect(SchemeURL.absoluteFile(path: "/a\0b") == nil)
    }

    @Test func wrongSchemeOrHost() {
        #expect(SchemeURL.resolve(url("https://example.com/a.png"), resourcesRoot: root, documentFolder: folder) == nil)
        #expect(SchemeURL.resolve(url("diptych://nowhere/a.png"), resourcesRoot: root, documentFolder: folder) == nil)
        #expect(SchemeURL.host(of: url("DIPTYCH://APP/x")) == .app)
    }

    @Test func mimeTypes() {
        #expect(SchemeURL.mimeType(forExtension: "html") == "text/html; charset=utf-8")
        #expect(SchemeURL.mimeType(forExtension: "JS") == "text/javascript; charset=utf-8")
        #expect(SchemeURL.mimeType(forExtension: "css") == "text/css; charset=utf-8")
        #expect(SchemeURL.mimeType(forExtension: "png") == "image/png")
        #expect(SchemeURL.mimeType(forExtension: "jpg") == "image/jpeg")
        #expect(SchemeURL.mimeType(forExtension: "JPEG") == "image/jpeg")
        #expect(SchemeURL.mimeType(forExtension: "gif") == "image/gif")
        #expect(SchemeURL.mimeType(forExtension: "svg") == "image/svg+xml")
        #expect(SchemeURL.mimeType(forExtension: "webp") == "image/webp")
        #expect(SchemeURL.mimeType(forExtension: "woff2") == "font/woff2")
        #expect(SchemeURL.mimeType(forExtension: "") == "application/octet-stream")
        #expect(SchemeURL.mimeType(forExtension: "zzz") == "application/octet-stream")
        #expect(SchemeURL.mimeType(for: URL(fileURLWithPath: "/a/b/pic.PNG")) == "image/png")
    }

    @Test func markdownExtensions() {
        for ext in ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "MD"] {
            #expect(SchemeURL.isMarkdownFile(URL(fileURLWithPath: "/x/y.\(ext)")))
        }
        #expect(!SchemeURL.isMarkdownFile(URL(fileURLWithPath: "/x/y.txt")))
        #expect(!SchemeURL.isMarkdownFile(URL(fileURLWithPath: "/x/md")))
    }
}
