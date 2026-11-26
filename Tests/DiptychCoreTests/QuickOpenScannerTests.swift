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
        paths += batch.map { $0.folder.isEmpty ? $0.name : $0.folder + "/" + $0.name }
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
        #expect(scanner.maxEntries == 30_000)
        #expect(scanner.excludedFolders.contains(NSHomeDirectory() + "/Library"))
        #expect(scanner.excludedFolders.contains("/Volumes"))
    }

    @Test func entryLimitCountsEveryEntryNotJustMarkdown() throws {
        let tree = try TempTree()
        for i in 0..<10 { try tree.file("other\(i).txt") }
        try tree.file("z.md")
        let (paths, summary) = scan(tree, FolderScanner(maxEntries: 5))
        #expect(paths.isEmpty)
        #expect(summary.hitEntryLimit)
        #expect(summary.isIncomplete)
        #expect(!summary.hitFileLimit)

        let (all, allSummary) = scan(tree, FolderScanner(maxEntries: 11))   // exactly enough
        #expect(all == ["z.md"])
        #expect(!allSummary.hitEntryLimit)
    }

    @Test func entryLimitCountsFoldersToo() throws {
        let tree = try TempTree()
        for i in 0..<6 { try tree.folder("empty\(i)") }
        try tree.file("sub/a.md")
        let (paths, summary) = scan(tree, FolderScanner(maxEntries: 6))
        #expect(paths.isEmpty)
        #expect(summary.hitEntryLimit)
    }

    @Test func excludedFoldersAreSkippedButNotTheRoot() throws {
        let tree = try TempTree()
        try tree.file("keep/a.md")
        try tree.file("Library/b.md")
        try tree.file("top.md")
        let excluded: Set<String> = [tree.root.appendingPathComponent("Library").standardizedFileURL.path]
        #expect(scan(tree, FolderScanner(excludedFolders: excluded)).0 == ["top.md", "keep/a.md"])
        // An excluded folder that is the root itself is still scanned.
        let rootExcluded: Set<String> = [tree.root.standardizedFileURL.path]
        #expect(scan(tree, FolderScanner(excludedFolders: rootExcluded)).0 == ["top.md", "keep/a.md", "Library/b.md"])
    }

    @Test func defaultExcludedFoldersUseTheHomeFolder() {
        let folders = FolderScanner.defaultExcludedFolders(home: "/Users/someone")
        #expect(folders.contains("/Users/someone/Library"))
        #expect(folders.contains("/Volumes"))
        #expect(!folders.contains("/Users/someone"))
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

    @Test func symlinkedFilesOpenTheirTarget() throws {
        let tree = try TempTree()
        try tree.file("notes/real.md")
        try tree.symlink("alias.md", to: "notes/real.md")
        var files: [FolderScanner.File] = []
        FolderScanner().scan(tree.root) { files += $0 }
        let alias = try #require(files.first { $0.name == "alias.md" })
        #expect(alias.isSymbolicLink)
        #expect(alias.folder == "")
        #expect(alias.url.path == tree.root.appendingPathComponent("notes/real.md").resolvingSymlinksInPath().path)
        let real = try #require(files.first { $0.name == "real.md" })
        #expect(!real.isSymbolicLink)
    }

    @Test func reportsInBatches() throws {
        let tree = try TempTree()
        for i in 0..<5 { try tree.file("f\(i).md") }
        var sizes: [Int] = []
        FolderScanner(batchSize: 2).scan(tree.root) { sizes.append($0.count) }
        #expect(sizes == [2, 2, 1])
    }

    @Test func cancellationIsCheckedWithinAFolder() throws {
        let tree = try TempTree()
        for i in 0..<20 { try tree.file("f\(i).md") }
        var checks = 0
        var found = 0
        let summary = FolderScanner(batchSize: 1).scan(tree.root, isCancelled: {
            checks += 1
            return checks > 6          // 1 check for the folder, then 1 per entry
        }) { found += $0.count }
        #expect(summary.cancelled)
        #expect(found == 5)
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
        #expect(summary.rootError != nil)
    }

    @Test func unreadableRootReportsAnError() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tree.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree.root.path) }
        let summary = FolderScanner().scan(tree.root) { _ in }
        #expect(summary.rootError != nil)
        #expect(summary.fileCount == 0)
    }

    @Test func unreadableSubfolderIsSkippedQuietly() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        try tree.file("locked/b.md")
        let locked = tree.root.appendingPathComponent("locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let (paths, summary) = scan(tree)
        #expect(paths == ["a.md"])
        #expect(summary.rootError == nil)
    }

    @Test func rootThatIsAFileReportsAnError() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        let summary = FolderScanner().scan(tree.root.appendingPathComponent("a.md")) { _ in }
        #expect(summary.rootError != nil)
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

    @Test func recentsSetAfterTheFilesStillComeFirstWithoutDuplicates() throws {
        let tree = try TempTree()
        try tree.file("a.md")
        try tree.file("b.md")
        var catalog = QuickOpenCatalog(root: tree.root)
        FolderScanner().scan(tree.root) { catalog.add($0) }
        #expect(catalog.candidates.map(\.item.displayPath) == ["a.md", "b.md"])
        catalog.setRecents([tree.root.appendingPathComponent("b.md")])
        #expect(catalog.candidates.map(\.item.displayPath) == ["b.md", "a.md"])
        #expect(catalog.candidates.map(\.item.isRecent) == [true, false])
    }

    @Test func symlinkToARecentDocumentIsNotADuplicate() throws {
        let tree = try TempTree()
        try tree.file("real.md")
        try tree.symlink("real-link.md", to: "real.md")
        try tree.folder("sub")
        try tree.symlink("sub/real.md", to: "../real.md")       // same name as its target
        let recent = tree.root.appendingPathComponent("real.md")
        var catalog = QuickOpenCatalog(root: tree.root, recents: [recent])
        FolderScanner().scan(tree.root) { catalog.add($0) }
        // real.md is listed once (as recent); the same-named link in sub/ is hidden behind it; the
        // differently named link stays findable by its own name and opens the real file.
        let items = catalog.candidates.map(\.item)
        #expect(items.map(\.displayPath) == ["real.md", "real-link.md"])
        #expect(items[1].url.resolvingSymlinksInPath().path == recent.resolvingSymlinksInPath().path)
        #expect(items[1].url.lastPathComponent == "real.md")
    }

    @Test func recentReachedThroughASymlinkedRootIsRecognised() throws {
        let tree = try TempTree()
        try tree.file("real/a.md")
        try tree.symlink("link", to: "real")
        // The root is the symlinked folder path; the recent is the real path.
        let root = tree.root.appendingPathComponent("link")
        var catalog = QuickOpenCatalog(root: root, recents: [tree.root.appendingPathComponent("real/a.md")])
        FolderScanner().scan(root) { catalog.add($0) }
        #expect(catalog.candidates.map(\.item.displayPath) == ["a.md"])
    }

    @Test func noRootMeansRecentsOnly() {
        let recents = [URL(fileURLWithPath: "/tmp/one.md"), URL(fileURLWithPath: NSHomeDirectory() + "/two.md")]
        let catalog = QuickOpenCatalog(root: nil, recents: recents)
        #expect(catalog.candidates.map(\.item.name) == ["one.md", "two.md"])
        #expect(catalog.candidates.last?.item.folder == "~")
    }
}
