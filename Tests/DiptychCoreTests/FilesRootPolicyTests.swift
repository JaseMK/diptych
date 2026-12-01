import Foundation
import Testing
@testable import DiptychCore

private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }
/// URLs compare by path in these tests: `URL(fileURLWithPath:)` and appended components can differ in a
/// trailing slash, which says nothing about which folder is meant.
private func paths(_ urls: [URL]?) -> [String]? { urls?.map { $0.standardizedFileURL.path } }
private func paths(_ url: URL?) -> String? { url?.standardizedFileURL.path }

private func always(_: URL) -> Bool { true }

@Suite("Files sidebar root policy")
struct FilesRootPolicyTests {
    // MARK: root(forFile:)

    @Test func inheritedRootWinsWhenItContainsTheFile() {
        let root = FolderRootPolicy.root(forFile: url("/notes/docs/sub/n.md"), inherited: url("/notes/docs"),
                                         recentRoots: [url("/notes/docs/sub")], exists: always)
        #expect(paths(root) == paths(url("/notes/docs")))
    }

    @Test func inheritedRootThatDoesNotContainTheFileIsIgnored() {
        let root = FolderRootPolicy.root(forFile: url("/elsewhere/n.md"), inherited: url("/notes/docs"),
                                         recentRoots: [], exists: always)
        #expect(paths(root) == paths(url("/elsewhere")))
    }

    @Test func inheritedRootThatNoLongerExistsFallsThrough() {
        let gone = url("/notes/docs")
        let recent = url("/notes")
        let root = FolderRootPolicy.root(forFile: url("/notes/docs/n.md"), inherited: gone, recentRoots: [recent],
                                         exists: { $0 != gone })
        #expect(root == recent)
    }

    @Test func deepestRecentRootThatContainsTheFileWins() {
        let recent = [url("/a"), url("/a/b/c"), url("/a/b"), url("/other")]
        let root = FolderRootPolicy.root(forFile: url("/a/b/c/d/n.md"), inherited: nil, recentRoots: recent, exists: always)
        #expect(paths(root) == paths(url("/a/b/c")))
    }

    @Test func recentRootsThatDoNotExistAreSkipped() {
        let deep = url("/a/b/c")
        let recent = [deep, url("/a")]
        let root = FolderRootPolicy.root(forFile: url("/a/b/c/n.md"), inherited: nil, recentRoots: recent,
                                         exists: { $0 != deep })
        #expect(paths(root) == paths(url("/a")))
    }

    @Test func fallsBackToTheFilesOwnFolder() {
        let root = FolderRootPolicy.root(forFile: url("/x/y/n.md"), inherited: nil, recentRoots: [url("/other")], exists: always)
        #expect(paths(root) == paths(url("/x/y")))
        let none = FolderRootPolicy.root(forFile: url("/x/y/n.md"), inherited: nil, recentRoots: [], exists: always)
        #expect(paths(none) == paths(url("/x/y")))
    }

    @Test func prefixLookalikeRootDoesNotContainTheFile() {
        let root = FolderRootPolicy.root(forFile: url("/a/bc/n.md"), inherited: url("/a/b"),
                                         recentRoots: [url("/a/b")], exists: always)
        #expect(paths(root) == paths(url("/a/bc")))
    }

    @Test func untitledDocumentUsesInheritedIfItExists() {
        #expect(paths(FolderRootPolicy.root(forFile: nil, inherited: url("/a"), recentRoots: [url("/b")], exists: always)) == paths(url("/a")))
        #expect(FolderRootPolicy.root(forFile: nil, inherited: url("/a"), recentRoots: [url("/b")], exists: { _ in false }) == nil)
        #expect(FolderRootPolicy.root(forFile: nil, inherited: nil, recentRoots: [url("/b")], exists: always) == nil)
    }

    @Test func defaultExistsCheckUsesTheFileSystem() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DiptychRoot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("n.md")
        try Data("x".utf8).write(to: file)
        #expect(FolderRootPolicy.folderExists(dir))
        #expect(!FolderRootPolicy.folderExists(file))
        #expect(!FolderRootPolicy.folderExists(dir.appendingPathComponent("missing")))
        #expect(paths(FolderRootPolicy.root(forFile: file, inherited: dir, recentRoots: [])) == paths(dir))
        #expect(paths(FolderRootPolicy.root(forFile: file, inherited: dir.appendingPathComponent("missing"), recentRoots: [])) == paths(dir))
    }

    // MARK: contains

    @Test func containsIsComponentWise() {
        #expect(FolderRootPolicy.contains(url("/a/b"), url("/a/b/c/d.md")))
        #expect(FolderRootPolicy.contains(url("/a/b"), url("/a/b")))
        #expect(!FolderRootPolicy.contains(url("/a/b"), url("/a/bc")))
        #expect(!FolderRootPolicy.contains(url("/a/b"), url("/a")))
        #expect(!FolderRootPolicy.contains(url("/a/b"), url("/x/a/b")))
        #expect(FolderRootPolicy.contains(url("/"), url("/a/b")))
    }

    @Test func containsIgnoresDotSegmentsAndTrailingSlashes() {
        #expect(FolderRootPolicy.contains(url("/a/b/"), url("/a/x/../b/c.md")))
        #expect(FolderRootPolicy.contains(url("/a/./b"), url("/a/b/c.md")))
    }

    @Test func varMatchesPrivateVar() {
        #expect(FolderRootPolicy.contains(url("/private/var/x"), url("/var/x/f.md")))
        #expect(FolderRootPolicy.contains(url("/var/x"), url("/private/var/x/f.md")))
        let root = FolderRootPolicy.root(forFile: url("/private/var/x/sub/f.md"), inherited: url("/var/x"),
                                         recentRoots: [], exists: always)
        #expect(paths(root) == paths(url("/var/x")))  // as given, not normalized
    }

    @Test func temporaryDirectoriesMatchTheirResolvedSpelling() {
        let tmp = FileManager.default.temporaryDirectory
        let resolved = tmp.resolvingSymlinksInPath()
        let file = tmp.appendingPathComponent("sub/n.md")
        #expect(FolderRootPolicy.contains(resolved, file))
        #expect(FolderRootPolicy.contains(tmp, resolved.appendingPathComponent("sub/n.md")))
        #expect(FolderRootPolicy.revealChain(for: file, under: resolved)?.count == 1)
    }

    // MARK: revealChain

    @Test func revealChainForADirectChildIsEmpty() {
        #expect(FolderRootPolicy.revealChain(for: url("/a/b/n.md"), under: url("/a/b"))?.isEmpty == true)
    }

    @Test func revealChainListsFoldersFromTheRootsChildDown() {
        let chain = FolderRootPolicy.revealChain(for: url("/a/b/c/d/n.md"), under: url("/a/b"))
        #expect(paths(chain) == paths([url("/a/b/c"), url("/a/b/c/d")]))
    }

    @Test func revealChainKeepsTheCallersSpellingOfTheRoot() throws {
        let chain = try #require(FolderRootPolicy.revealChain(for: url("/private/var/x/c/n.md"), under: url("/var/x")))
        #expect(paths(chain) == paths([url("/var/x/c")]))
    }

    @Test func revealChainIsNilOutsideTheRoot() {
        #expect(FolderRootPolicy.revealChain(for: url("/x/n.md"), under: url("/a/b")) == nil)
        #expect(FolderRootPolicy.revealChain(for: url("/a/bc/n.md"), under: url("/a/b")) == nil)
        #expect(FolderRootPolicy.revealChain(for: url("/a/n.md"), under: url("/a/b")) == nil)
    }

    // MARK: addingRecentRoot

    @Test func addingARootPutsItFirst() {
        let result = FolderRootPolicy.addingRecentRoot(url("/c"), to: [url("/a"), url("/b")])
        #expect(paths(result) == paths([url("/c"), url("/a"), url("/b")]))
    }

    @Test func addingAnExistingRootMovesItToTheFront() {
        let result = FolderRootPolicy.addingRecentRoot(url("/b"), to: [url("/a"), url("/b"), url("/c")])
        #expect(paths(result) == paths([url("/b"), url("/a"), url("/c")]))
    }

    @Test func recentRootsAreDedupedByNormalizedPath() {
        let result = FolderRootPolicy.addingRecentRoot(url("/private/var/x"), to: [url("/a"), url("/var/x"), url("/a/./b/..")])
        #expect(paths(result) == paths([url("/private/var/x"), url("/a")]))
    }

    @Test func recentRootsAreCappedAtTen() {
        var recent: [URL] = []
        for n in 0..<12 { recent = FolderRootPolicy.addingRecentRoot(url("/r\(n)"), to: recent) }
        #expect(recent.count == FolderRootPolicy.maxRecentRoots)
        #expect(FolderRootPolicy.maxRecentRoots == 10)
        #expect(recent.first == url("/r11"))
        #expect(recent.last == url("/r2"))
        // Re-adding an old one at the cap keeps ten.
        let again = FolderRootPolicy.addingRecentRoot(url("/r5"), to: recent)
        #expect(again.count == 10)
        #expect(again.first == url("/r5"))
    }

    // MARK: enclosingFolders

    @Test func enclosingFoldersGoUpToTheVolumeRoot() {
        #expect(paths(FolderRootPolicy.enclosingFolders(of: url("/a/b/c"))) == paths([url("/a/b"), url("/a"), url("/")]))
        #expect(paths(FolderRootPolicy.enclosingFolders(of: url("/a"))) == paths([url("/")]))
        #expect(paths(FolderRootPolicy.enclosingFolders(of: url("/a/b/c/"))) == paths([url("/a/b"), url("/a"), url("/")]))
    }

    @Test func enclosingFoldersOfTheVolumeRootIsEmpty() {
        #expect(FolderRootPolicy.enclosingFolders(of: url("/")).isEmpty)
    }

    // MARK: movedRoot

    @Test func renamedRootFollowsTheFile() {
        let moved = FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/a/notes/sub/c.md"),
                                               movedTo: url("/a/notes-moved/sub/c.md"))
        #expect(paths(moved) == "/a/notes-moved")
    }

    @Test func rootMovedWithAFolderAboveItFollowsTheFile() {
        let moved = FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/a/notes/c.md"),
                                               movedTo: url("/b/archive/notes/c.md"))
        #expect(paths(moved) == "/b/archive/notes")
    }

    @Test func fileRenamedTooStillFollows() {
        let moved = FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/a/notes/sub/c.md"),
                                               movedTo: url("/a/renamed/sub/c2.md"))
        #expect(paths(moved) == "/a/renamed")
    }

    @Test func foldersBelowTheRootMustMatch() {
        #expect(FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/a/notes/sub/c.md"),
                                           movedTo: url("/a/elsewhere/other/c.md")) == nil)
    }

    @Test func fileThatWasNotInsideTheRootGivesNil() {
        #expect(FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/b/c.md"), movedTo: url("/x/c.md")) == nil)
    }

    @Test func fileMovedToTheVolumeRootGivesNil() {
        // Nothing is left above the file's folders for the root to be.
        #expect(FolderRootPolicy.movedRoot(url("/a/notes"), file: url("/a/notes/sub/c.md"),
                                           movedTo: url("/sub/c.md")) == nil)
    }

    @Test func sameFolderIgnoresTheVarSpelling() {
        #expect(FolderRootPolicy.sameFolder(url("/var/x/notes"), url("/private/var/x/notes")))
        #expect(!FolderRootPolicy.sameFolder(url("/a/notes"), url("/a/notes/sub")))
    }
}
