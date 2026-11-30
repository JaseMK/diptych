import Foundation
import Testing
@testable import DiptychCore

// Custom preview styles (PLAN.md §11.1).

@Suite struct StyleIDTests {
    @Test func parsesBuiltInAndUserStyles() {
        #expect(StyleID(rawValue: "github") == .github)
        #expect(StyleID(rawValue: "academic") == .academic)
        #expect(StyleID(rawValue: "book") == .book)
        #expect(StyleID(rawValue: "user:Night Reader.css") == .user(fileName: "Night Reader.css"))
        #expect(StyleID(rawValue: "user:Old.CSS") == .user(fileName: "Old.CSS"))
    }

    @Test func unknownOrMalformedIsGitHub() {
        for raw in ["", "Academic", "fancy", "user:", "user:.css", "user:.hidden.css", "user:notes.txt",
                    "user:sub/x.css", "user:..\\x.css", "user:a\0.css", "user:../../x.css"] {
            #expect(StyleID(rawValue: raw) == .github, "\(raw)")
        }
    }

    @Test func roundTripsAndAttributes() {
        for id in [StyleID.github, .academic, .book, .user(fileName: "Mine.css")] {
            #expect(StyleID(rawValue: id.rawValue) == id)
        }
        #expect(StyleID.user(fileName: "Mine.css").rawValue == "user:Mine.css")
        #expect(StyleID.academic.dataStyleAttribute == "academic")
        #expect(StyleID.user(fileName: "Mine.css").dataStyleAttribute == "user")
        #expect(StyleID.book.builtInStylesheetPath == "styles/book.css")
        #expect(StyleID.github.builtInStylesheetPath == nil)
        #expect(StyleID.user(fileName: "Mine.css").builtInStylesheetPath == nil)
        #expect(StyleID.user(fileName: "Mine.css").userFileName == "Mine.css")
        #expect(StyleID.github.userFileName == nil)
        #expect(StyleID.builtIns.map(\.displayName) == ["GitHub", "Academic", "Book"])
        #expect(StyleID.user(fileName: "My Style.css").displayName == "My Style")
    }
}

@Suite struct StyleCatalogTests {
    @Test func folderIsInApplicationSupport() {
        let support = URL(fileURLWithPath: "/Users/me/Library/Application Support", isDirectory: true)
        #expect(StyleCatalog.stylesFolder(applicationSupport: support).path
                == "/Users/me/Library/Application Support/Diptych/Styles")
    }

    @Test func styleFileNames() {
        #expect(StyleCatalog.isUserStyleFileName("a.css"))
        #expect(StyleCatalog.isUserStyleFileName("Report 2.CSS"))
        #expect(StyleCatalog.isUserStyleFileName("v1.2.css"))
        #expect(!StyleCatalog.isUserStyleFileName(".css"))
        #expect(!StyleCatalog.isUserStyleFileName(".hidden.css"))
        #expect(!StyleCatalog.isUserStyleFileName("font.woff2"))
        #expect(!StyleCatalog.isUserStyleFileName("css"))
        #expect(!StyleCatalog.isUserStyleFileName("dir/a.css"))
        #expect(StyleCatalog.displayName(forFileName: "Report 2.CSS") == "Report 2")
    }

    @Test func listsAndSortsLikeTheFinder() {
        let names = ["zeta.css", "Alpha.css", "style 10.css", "style 2.css", "notes.txt", ".DS_Store", "fonts"]
        #expect(StyleCatalog.userStyles(fileNames: names).compactMap(\.userFileName)
                == ["Alpha.css", "style 2.css", "style 10.css", "zeta.css"])
    }

    @Test func listsAFolderSkippingFoldersAndOtherFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("StyleCatalogTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.css"), withIntermediateDirectories: true)
        for name in ["Book Club.css", "a.css", "font.woff2", ".secret.css"] {
            try Data("p{}".utf8).write(to: folder.appendingPathComponent(name))
        }
        #expect(StyleCatalog.userStyles(in: folder).compactMap(\.userFileName) == ["a.css", "Book Club.css"])
        #expect(StyleCatalog.userStyles(in: folder.appendingPathComponent("absent")).isEmpty)
    }

    @Test func samplesAreOfferedOnceAndNeverOverwrite() {
        let available = ["Nord.css", "Dracula.css", "README.txt", ".hidden.css", "Solarized.css"]
        // First run: every sample, sorted; non-styles are skipped.
        #expect(StyleCatalog.samplesToInstall(available: available, alreadyOffered: [], existing: [])
                == ["Dracula.css", "Nord.css", "Solarized.css"])
        // A file of the same name (any case) is never overwritten.
        #expect(StyleCatalog.samplesToInstall(available: available, alreadyOffered: [], existing: ["dracula.CSS", "Mine.css"])
                == ["Nord.css", "Solarized.css"])
        // A sample offered before and since deleted is not offered again; a new sample is.
        #expect(StyleCatalog.samplesToInstall(available: available + ["Gruvbox.css"],
                                              alreadyOffered: ["Dracula.css", "Nord.css", "Solarized.css"], existing: [])
                == ["Gruvbox.css"])
    }

    @Test func pickerKeepsAMissingChosenStyle() {
        let available: [StyleID] = [.user(fileName: "a.css")]
        #expect(StyleCatalog.userPickerEntries(available: available, selected: .book)
                == [.init(style: .user(fileName: "a.css"), title: "a", isMissing: false)])
        #expect(StyleCatalog.userPickerEntries(available: available, selected: .user(fileName: "a.css")).count == 1)
        let entries = StyleCatalog.userPickerEntries(available: available, selected: .user(fileName: "Gone.css"))
        #expect(entries.last == .init(style: .user(fileName: "Gone.css"), title: "Gone (missing)", isMissing: true))
        #expect(StyleCatalog.userPickerEntries(available: [], selected: .github).isEmpty)
    }
}

@Suite struct SchemeURLStyleHostTests {
    let root = URL(fileURLWithPath: "/App/preview", isDirectory: true)
    let styles = URL(fileURLWithPath: "/Users/me/Library/Application Support/Diptych/Styles", isDirectory: true)

    func resolve(_ s: String, styles: URL? = nil) -> String? {
        SchemeURL.resolve(URL(string: s)!, resourcesRoot: root, documentFolder: nil, stylesFolder: styles ?? self.styles)?.path
    }

    @Test func servesFilesInTheStylesFolder() {
        #expect(SchemeURL.host(of: URL(string: "diptych://style/a.css")!) == .style)
        #expect(resolve("diptych://style/Night%20Reader.css?v=3") == styles.path + "/Night Reader.css")
        #expect(resolve("diptych://style/fonts/Inter.woff2") == styles.path + "/fonts/Inter.woff2")
        #expect(resolve("diptych://style/./a.css") == styles.path + "/a.css")
    }

    @Test func rejectsEscapesAndTheFolderItself() {
        #expect(resolve("diptych://style/") == nil)
        #expect(resolve("diptych://style") == nil)
        #expect(resolve("diptych://style/%2e%2e/secret") == nil)
        #expect(resolve("diptych://style/fonts/..%2f..%2fsecret") == nil)
        #expect(SchemeURL.styleResource(path: "/../x.css", folder: styles) == nil)
        #expect(SchemeURL.styleResource(path: "/a\\b.css", folder: styles) == nil)
        #expect(SchemeURL.styleResource(path: "/a\0.css", folder: styles) == nil)
        #expect(SchemeURL.styleResource(path: "/%5E%5E/x.css".removingPercentEncoding!, folder: styles) == nil)
        #expect(SchemeURL.styleResource(path: "/a.css", folder: nil) == nil)
        // Without a styles folder nothing is served, and other hosts are unaffected.
        #expect(SchemeURL.resolve(URL(string: "diptych://style/a.css")!, resourcesRoot: root, documentFolder: nil) == nil)
        #expect(resolve("diptych://app/preview.css") == root.path + "/preview.css")
    }

    @Test func linksToStyleFilesAreCancelled() {
        #expect(LinkPolicy.classify(URL(string: "diptych://style/a.css"), isLinkActivation: true, documentFolder: nil) == .cancel)
        #expect(LinkPolicy.classify(URL(string: "diptych://style/a.css"), isLinkActivation: false, documentFolder: nil) == .cancel)
    }
}

@Suite struct ReadingSettingsStyleTests {
    func decode(_ json: String) throws -> ReadingSettings {
        try JSONDecoder().decode(ReadingSettings.self, from: Data(json.utf8))
    }

    @Test func defaultsAreStyleDefaultFontAndGitHub() {
        #expect(ReadingSettings.default.font == .auto)
        #expect(ReadingSettings.default.style == "github")
        #expect(ReadingSettings.default.width == .medium)
        #expect(ReadingSettings.default.theme == .auto)
    }

    @Test func settingsFromBeforeStylesStillDecode() throws {
        // 1.1–1.3 stored font, width and theme only; "system" was simply the default then.
        #expect(try decode(#"{"font":"system","theme":"sepia","width":"wide"}"#)
                == ReadingSettings(font: .auto, width: .wide, theme: .sepia, style: "github"))
        #expect(try decode(#"{"font":"serif","theme":"dark","width":"narrow"}"#)
                == ReadingSettings(font: .serif, width: .narrow, theme: .dark, style: "github"))
    }

    @Test func systemIsKeptOnceAStyleIsStored() throws {
        #expect(try decode(#"{"font":"system","style":"book","theme":"auto","width":"medium"}"#).font == .system)
    }

    @Test func missingAndUnknownValuesFallBackKeyByKey() throws {
        #expect(try decode("{}") == .default)
        #expect(try decode(#"{"font":"comic","width":"huge","theme":"neon","style":"user:Mine.css"}"#)
                == ReadingSettings(font: .auto, width: .medium, theme: .auto, style: "user:Mine.css"))
        #expect(try decode(#"{"font":3,"style":7}"#) == .default)
    }

    @Test func roundTrips() throws {
        let settings = ReadingSettings(font: .mono, width: .full, theme: .light, style: "user:A b.css")
        #expect(try JSONDecoder().decode(ReadingSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }
}

@Suite struct ExportStyleTests {
    let bundled = ExportDocument.orderedStylesheets([
        ("print.css", "print"),
        ("styles/book.css", "book"),
        ("preview.css", "preview"),
        ("styles/academic.css", "academic"),
        ("vendor/gh-markdown.css", "gh"),
    ])

    @Test func builtInStylesComeAfterTheAppCSSAndBeforePrint() {
        #expect(bundled.map(\.name) == ["vendor/gh-markdown.css", "preview.css", "styles/academic.css", "styles/book.css", "print.css"])
        // Names never misfile a style as print, dark or light CSS.
        let odd = ExportDocument.orderedStylesheets([("styles/darkprint.css", "x")])
        #expect(odd.first?.media == nil)
    }

    @Test func keepsOnlyTheChosenBuiltInStyle() {
        #expect(ExportDocument.stylesheets(bundled, for: .academic, userCSS: nil).map(\.name)
                == ["vendor/gh-markdown.css", "preview.css", "styles/academic.css", "print.css"])
        #expect(ExportDocument.stylesheets(bundled, for: .github, userCSS: "ignored").map(\.name)
                == ["vendor/gh-markdown.css", "preview.css", "print.css"])
    }

    @Test func inlinesTheUserStyleLast() {
        let sheets = ExportDocument.stylesheets(bundled, for: .user(fileName: "Mine.css"), userCSS: "body{color:red}")
        #expect(sheets.map(\.name) == ["vendor/gh-markdown.css", "preview.css", "print.css", "Styles/Mine.css"])
        #expect(sheets.last?.css == "body{color:red}")
        #expect(sheets.last?.media == nil)
        // An unreadable (missing) user style adds nothing: the export is GitHub.
        #expect(ExportDocument.stylesheets(bundled, for: .user(fileName: "Gone.css"), userCSS: nil).count == 3)
    }

    @Test func writesDataStyleOnTheHTMLElement() {
        #expect(ExportDocument(title: "T", bodyHTML: "", style: .book).render().contains(#"<html lang="en" data-style="book">"#))
        #expect(ExportDocument(title: "T", bodyHTML: "", style: .user(fileName: "x.css")).render().contains(#"data-style="user""#))
        #expect(ExportDocument(title: "T", bodyHTML: "").render().contains("<html lang=\"en\">\n"))
    }
}
