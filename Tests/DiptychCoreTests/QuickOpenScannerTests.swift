import Foundation
import Testing
@testable import DiptychCore

/// A temporary folder tree, removed when the test ends.
private final class TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiptychQuickOpen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Creates the file (and its folders) at a relative path.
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
}

/// Scans and returns relative paths in scan order, plus the summary.
private func scan(_ tree: TempTree, _ scanner: FolderScanner = FolderScanner()) -> ([String], FolderScanner.Summary) {
    var paths: [String] = []
    let summary = scanner.scan(tree.root) { batch in
        paths += batch.map { $0.folder.isEmpty ? $0.url.lastPathComponent : $0.folder + "/" + $0.url.lastPathComponent }
    }
    return (paths, summary)
}

@Suite("Quick Open folder scanning")
struct QuickOpenScannerTests {
    @Test func findsMarkdownFilesBreadthFirstInNameOrder() throws {
        let tree = try TempTree()
        for path in ["b.md", "A.markdown", "notes.txt", "image.png", "sub/z.md", "sub/deeper/y.mdown",
                     "sub/a.MD", "file10.md", "file2.md", "other/x.mkd"] {
            try tree.file(path)
        }
        let (paths, summary) = scan(tree)
        #expect(paths == ["A.markdown", "b.md", "file2.md", "file10.md",
                          "other/x.mkd", "sub/a.MD", "sub/z.md", "sub/deeper/y.mdown"])
        #expect(summary.fileCount == 8)
        #expect(!summary.hitFileLimit && !summary.hitDepthLimit && !summary.cancelled)
    }

    @Test func fileURLsAndFoldersAreConsistent() throws {
        let tree = try TempTree()
        try tree.file("docs/guides/intro.md")
        var files: [FolderScanner.File] = []
        FolderScanner().scan(tree.root) { files += $0 }
        #expect(files.count == 1)
        #expect(files[0].folder == "docs/guides")
        #expect(files[0].url == tree.root.appendingPathComponent("docs/guides/intro.md"))
    }

    @Test func skipsHiddenToolAndBuildFolders() throws {
        let tree = try TempTree()
        for path in ["keep.md", ".hidden.md", ".config/a.md", ".git/b.md", "node_modules/pkg/readme.md",
                     ".build/c.md", "build/d.md", "Build/e.md", "DerivedData/f.md", "sub/build/g.md",
                     "sub/node_modules/h.md", "sub/keep2.md", "builds/kept.md"] {
            try tree.file(path)
        }
        let (paths, _) = scan(tree)
        #expect(paths == ["keep.md", "builds/kept.md", "sub/keep2.md"])
    }

    @Test func skipsFilesWithTheHiddenFlag() throws {
        let tree = try TempTree()
        try tree.file("shown.md")
        try tree.file("flagged.md")
        var url = tree.root.appendingPathComponent("flagged.md")
        var values = URLResourceValues()
        values.isHidden = true
        try url.setResourceValues(values)
        #expect(scan(tree).0 == ["shown.md"])
    }

    @Test func skipsPackagesAndBundles() throws {
        let tree = try TempTree()
        try tree.file("Thing.app/Contents/readme.md")
        try tree.file("Notes.textbundle/text.md")
        try tree.file("Plugin.bundle/info.md")
        try tree.file("folder.md/inside.md")   // a plain folder whose name looks like a file is searched
        try tree.file("top.md")
        let (paths, _) = scan(tree)
        #expect(paths == ["top.md", "folder.md/inside.md"])
    }

    @Test func isSkippedFolderRules() {
        for name in [".git", ".anything", "node_modules", ".build", "build", "BUILD", "DerivedData", "deriveddata"] {
            #expect(FolderScanner.isSkippedFolder(named: name), "\(name)")
        }
        for name in ["docs", "builds", "build-notes", "Derived", "modules"] {
            #expect(!FolderScanner.isSkippedFolder(named: name), "\(name)")
        }
    }

    @Test func depthLimit() throws {
        let tree = try TempTree()
        // A file at every level: d0.md in the root, d1.md one folder down, ... d10.md ten folders down.
        var path = ""
        for level in 0...10 {
            try tree.file(path + "d\(level).md")
            path += "l\(level + 1)/"
        }
        let (paths, summary) = scan(tree, FolderScanner(maxDepth: 8))
        #expect(paths.count == 9)
        #expect(paths.last?.hasSuffix("d8.md") == true)
        #expect(summary.hitDepthLimit)
        #expect(!summary.hitFileLimit)

        let (shallow, shallowSummary) = scan(tree, FolderScanner(maxDepth: 0))
        #expect(shallow == ["d0.md"])
        #expect(shallowSummary.hitDepthLimit)

        let (all, allSummary) = scan(tree, FolderScanner(maxDepth: 10))
        #expect(all.count == 11)
        #expect(!allSummary.hitDepthLimit)
    }

    @Test func defaultLimits() {
        let scanner = FolderScanner()
        #expect(scanner.maxDepth == 8)
        #expect(scanner.maxFiles == 5_000)
    }

    @Test func fileLimit() throws {
        let tree = try TempTree()
        for i in 0..<8 { try tree.file("f\(i).md") }
        let (paths, summary) = scan(tree, FolderScanner(maxFiles: 5))
        #expect(paths == ["f0.md", "f1.md", "f2.md", "f3.md", "f4.md"])
        #expect(summary.fileCount == 5)
        #expect(summary.hitFileLimit)

        // Exactly at the limit is not "cut short".
        let (exact, exactSummary) = scan(tree, FolderScanner(maxFiles: 8))
        #expect(exact.count == 8)
        #expect(!exactSummary.hitFileLimit)
    }

    @Test func fileLimitKeepsTheShallowestFiles() throws {
        let tree = try TempTree()
        try tree.file("a/deep.md")
        try tree.file("z.md")
        let (paths, summary) = scan(tree, FolderScanner(maxFiles: 1))
        #expect(paths == ["z.md"])
        #expect(summary.hitFileLimit)
    }

    @Test func doesNotFollowSymlinkedFoldersSoLoopsEnd() throws {
        let tree = try TempTree()
        try tree.file("a/real.md")
        try tree.symlink("a/loop", to: "..")                       // a → root → a → …
        try tree.symlink("a/self", to: ".")
        try tree.symlink("elsewhere", to: tree.root.appendingPathComponent("a").path)
        let (paths, summary) = scan(tree)
        #expect(paths == ["a/real.md"])
        #expect(!summary.hitDepthLimit)
    }

    @Test func listsSymlinkedMarkdownFilesButNotBrokenOnes() throws {
        let tree = try TempTree()
        try tree.file("real.md")
        try tree.symlink("alias.md", to: "real.md")
        try tree.symlink("broken.md", to: "missing.md")
        try tree.folder("dir.md")
        try tree.symlink("dirlink.md", to: "dir.md")               // a symlink to a folder named like a file
        let (paths, _) = scan(tree)
        #expect(paths == ["alias.md", "real.md"])
    }

    @Test func reportsInBatches() throws {
        let tree = try TempTree()
        for i in 0..<5 { try tree.file("f\(i).md") }
        var sizes: [Int] = []
        FolderScanner(batchSize: 2).scan(tree.root) { sizes.append($0.count) }
        #expect(sizes == [2, 2, 1])
    }

    @Test func cancellation() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        var batches = 0
        let summary = FolderScanner().scan(tree.root, isCancelled: { true }) { _ in batches += 1 }
        #expect(summary.cancelled)
        #expect(batches == 0)
    }

    @Test func missingRootIsEmpty() {
        let missing = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        var called = false
        let summary = FolderScanner().scan(missing) { _ in called = true }
        #expect(summary.fileCount == 0)
        #expect(!called)
    }
}

@Suite("Quick Open catalog")
struct QuickOpenCatalogTests {
    @Test func recentsFirstThenFolderFilesWithoutDuplicates() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        try tree.file("sub/b.md")
        try tree.file("c.md")
        let outside = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Elsewhere/x.md")
        let recents = [outside, tree.root.appendingPathComponent("sub/b.md"), outside]   // duplicate recent too

        var catalog = QuickOpenCatalog(root: tree.root, recents: recents)
        FolderScanner().scan(tree.root) { catalog.add($0) }

        let items = catalog.candidates.map(\.item)
        #expect(items.map(\.displayPath) == ["~/Elsewhere/x.md", "sub/b.md", "a.md", "c.md"])
        #expect(items.map(\.isRecent) == [true, true, false, false])

        // Empty query keeps this order.
        #expect(QuickOpenRanker.rank("", in: catalog.candidates).results.map(\.item.displayPath)
                == ["~/Elsewhere/x.md", "sub/b.md", "a.md", "c.md"])
    }

    @Test func recentInRootHasEmptyFolder() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        let catalog = QuickOpenCatalog(root: tree.root, recents: [tree.root.appendingPathComponent("a.md")])
        #expect(catalog.candidates.first?.item.folder == "")
    }

    @Test func noRootMeansRecentsOnly() {
        let recents = [URL(fileURLWithPath: "/tmp/one.md"), URL(fileURLWithPath: NSHomeDirectory() + "/two.md")]
        let catalog = QuickOpenCatalog(root: nil, recents: recents)
        #expect(catalog.candidates.map(\.item.name) == ["one.md", "two.md"])
        #expect(catalog.candidates.last?.item.folder == "~")
    }
}
