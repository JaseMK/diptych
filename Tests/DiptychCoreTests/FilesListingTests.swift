import Foundation
import Testing
@testable import DiptychCore

/// A temporary folder tree, removed when the test ends.
private final class FilesTempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiptychFiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func file(_ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# \(path)\n".utf8).write(to: url)
    }

    func folder(_ path: String) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }

    func symlink(_ path: String, to destination: String) throws {
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(path).path,
                                                   withDestinationPath: destination)
    }

    func list(maxEntries: Int = FolderListing.defaultMaxEntries) throws -> FolderListing {
        try FolderListing.list(root, maxEntries: maxEntries)
    }
}

@Suite("Files sidebar folder listing")
struct FilesListingTests {
    @Test func listsOnlyMarkdownFilesAndFolders() throws {
        let tree = try FilesTempTree()
        for path in ["a.md", "B.MD", "c.markdown", "d.mdown", "e.mkd", "notes.txt", "image.png", "noext"] {
            try tree.file(path)
        }
        try tree.folder("sub")
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["sub", "a.md", "B.MD", "c.markdown", "d.mdown", "e.mkd"])
        #expect(listing.omittedCount == 0)
    }

    @Test func leavesOutHiddenItemsAndSkippedFolders() throws {
        let tree = try FilesTempTree()
        try tree.file(".hidden.md")
        try tree.file("visible.md")
        for dir in [".dotfolder", ".git", "node_modules", "build", "Build", ".build", "DerivedData", "docs"] {
            try tree.folder(dir)
        }
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["docs", "visible.md"])
    }

    @Test func leavesOutPackagesAndBundles() throws {
        let tree = try FilesTempTree()
        try tree.folder("X.app")
        try tree.folder("Doc.textbundle")
        try tree.folder("plain")
        try tree.file("x.md")
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["plain", "x.md"])
    }

    @Test func foldersFirstThenFilesInFinderOrder() throws {
        let tree = try FilesTempTree()
        for path in ["file10.md", "file2.md", "file1.md", "Zebra.md", "apple.md"] { try tree.file(path) }
        for dir in ["b", "A", "dir10", "dir2"] { try tree.folder(dir) }
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["A", "b", "dir2", "dir10",
                                                "apple.md", "file1.md", "file2.md", "file10.md", "Zebra.md"])
        #expect(listing.entries.prefix(4).allSatisfy { $0.kind == .folder && $0.isFolder })
        #expect(listing.entries.suffix(5).allSatisfy { $0.kind == .file && !$0.isFolder })
    }

    @Test func finderOrderIsTotalAndNumeric() {
        #expect(FolderListing.finderOrder("file2", "file10"))
        #expect(!FolderListing.finderOrder("file10", "file2"))
        #expect(FolderListing.finderOrder("a", "B"))
        #expect(FolderListing.finderOrder("B", "c"))
        // Names that compare equal for localized standard compare still have one order.
        let a = "a", b = "A"
        #expect(FolderListing.finderOrder(a, b) != FolderListing.finderOrder(b, a))
        #expect(!FolderListing.finderOrder("same", "same"))
    }

    @Test func entryURLsAreThePlainFolderPlusName() throws {
        let tree = try FilesTempTree()
        try tree.file("a.md")
        try tree.folder("sub")
        let listing = try tree.list()
        #expect(listing.entries[0].url == tree.root.appendingPathComponent("sub"))
        #expect(listing.entries[0].openURL == listing.entries[0].url)
        #expect(listing.entries[1].url == tree.root.appendingPathComponent("a.md"))
        #expect(listing.entries[1].openURL == listing.entries[1].url)
    }

    @Test func symlinkedMarkdownFileOpensTheTarget() throws {
        let tree = try FilesTempTree()
        try tree.file("real/target.md")
        try tree.symlink("link.md", to: tree.root.appendingPathComponent("real/target.md").path)
        let listing = try tree.list()
        let link = try #require(listing.entries.first { $0.name == "link.md" })
        #expect(link.kind == .file)
        #expect(link.url == tree.root.appendingPathComponent("link.md"))
        #expect(link.openURL.path == tree.root.appendingPathComponent("real/target.md").resolvingSymlinksInPath().path)
        #expect(link.openURL != link.url)
    }

    @Test func symlinkedFolderIsListedAsSuch() throws {
        let tree = try FilesTempTree()
        try tree.folder("real")
        try tree.symlink("linked", to: tree.root.appendingPathComponent("real").path)
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["linked", "real"])
        #expect(listing.entries[0].kind == .symlinkedFolder)
        #expect(listing.entries[0].isFolder)
        #expect(listing.entries[0].url == tree.root.appendingPathComponent("linked"))
        #expect(listing.entries[1].kind == .folder)
    }

    @Test func brokenAndNonMarkdownSymlinksAreLeftOut() throws {
        let tree = try FilesTempTree()
        try tree.file("real.md")
        try tree.file("plain.txt")
        try tree.symlink("broken.md", to: tree.root.appendingPathComponent("missing.md").path)
        try tree.symlink("broken-dir", to: tree.root.appendingPathComponent("missing-dir").path)
        try tree.symlink("text.txt", to: tree.root.appendingPathComponent("plain.txt").path)
        let listing = try tree.list()
        #expect(listing.entries.map(\.name) == ["real.md"])
    }

    @Test func entryLimitCountsOmittedAfterSorting() throws {
        let tree = try FilesTempTree()
        try tree.folder("d1")
        try tree.folder("d2")
        for n in 1...5 { try tree.file("f\(n).md") }
        try tree.file("skipped.txt")
        let listing = try tree.list(maxEntries: 4)
        // Folders come first, so the cap cuts files.
        #expect(listing.entries.map(\.name) == ["d1", "d2", "f1.md", "f2.md"])
        #expect(listing.omittedCount == 3)

        let all = try tree.list(maxEntries: 7)
        #expect(all.entries.count == 7)
        #expect(all.omittedCount == 0)

        let none = try tree.list(maxEntries: 0)
        #expect(none.entries.isEmpty)
        #expect(none.omittedCount == 7)
    }

    @Test func emptyFolderListsNothing() throws {
        let tree = try FilesTempTree()
        let listing = try tree.list()
        #expect(listing.entries.isEmpty)
        #expect(listing.omittedCount == 0)
    }

    @Test func throwsWhenTheFolderCannotBeListed() throws {
        let tree = try FilesTempTree()
        let missing = tree.root.appendingPathComponent("nope")
        #expect(throws: (any Error).self) { try FolderListing.list(missing) }
        try tree.file("a.md")
        let notAFolder = tree.root.appendingPathComponent("a.md")
        #expect(throws: (any Error).self) { try FolderListing.list(notAFolder) }
    }
}
