import Foundation
import Testing
@testable import DiptychCore

@Suite struct RemoteContentPolicyTests {
    // MARK: Setting

    @Test func settingDecodesTolerantly() {
        #expect(RemoteContentSetting(stored: nil) == .notInDownloaded)
        #expect(RemoteContentSetting(stored: "") == .notInDownloaded)
        #expect(RemoteContentSetting(stored: "sometimes") == .notInDownloaded)
        #expect(RemoteContentSetting(stored: "always") == .always)
        #expect(RemoteContentSetting(stored: "notInDownloaded") == .notInDownloaded)
        #expect(RemoteContentSetting(stored: "never") == .never)
        #expect(RemoteContentSetting.default == .notInDownloaded)
    }

    @Test func settingRoundTrips() {
        for setting in RemoteContentSetting.allCases {
            #expect(RemoteContentSetting(stored: setting.rawValue) == setting)
        }
    }

    // MARK: Should block

    func block(_ setting: RemoteContentSetting, quarantined: Bool = false, untitled: Bool = false,
               allowed: Bool = false) -> Bool {
        RemoteContentPolicy.shouldBlock(setting: setting, isQuarantined: quarantined, isUntitled: untitled,
                                        allowedForWindow: allowed)
    }

    @Test func alwaysNeverBlocks() {
        #expect(!block(.always))
        #expect(!block(.always, quarantined: true))
        #expect(!block(.always, untitled: true))
    }

    @Test func notInDownloadedBlocksOnlyQuarantinedFiles() {
        #expect(block(.notInDownloaded, quarantined: true))
        #expect(!block(.notInDownloaded, quarantined: false))
        // An untitled document cannot have been downloaded (a stale flag is ignored).
        #expect(!block(.notInDownloaded, quarantined: true, untitled: true))
        #expect(!block(.notInDownloaded, untitled: true))
    }

    @Test func neverBlocksEveryDocument() {
        #expect(block(.never))
        #expect(block(.never, quarantined: true))
        #expect(block(.never, untitled: true))
    }

    @Test func loadingInTheWindowWins() {
        for setting in RemoteContentSetting.allCases {
            for quarantined in [false, true] {
                for untitled in [false, true] {
                    #expect(!block(setting, quarantined: quarantined, untitled: untitled, allowed: true))
                }
            }
        }
    }

    @Test func barNeedsBlockingAndSomethingRemote() {
        #expect(RemoteContentPolicy.hasBlockedContent(isBlocking: true, remoteCount: 2))
        #expect(!RemoteContentPolicy.hasBlockedContent(isBlocking: true, remoteCount: 0))
        #expect(!RemoteContentPolicy.hasBlockedContent(isBlocking: false, remoteCount: 3))
    }

    // MARK: Quarantine

    @Test func quarantineAttributeIsDetected() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diptych-rc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("downloaded file.md")
        try Data("![x](https://example.com/x.png)\n".utf8).write(to: file)
        #expect(!RemoteContentPolicy.isQuarantined(file))

        let value = Array("0083;67890abc;Safari;".utf8)
        let status = file.withUnsafeFileSystemRepresentation { path in
            setxattr(path!, RemoteContentPolicy.quarantineAttribute, value, value.count, 0, 0)
        }
        try #require(status == 0)
        #expect(RemoteContentPolicy.isQuarantined(file))

        _ = file.withUnsafeFileSystemRepresentation { removexattr($0!, RemoteContentPolicy.quarantineAttribute, 0) }
        #expect(!RemoteContentPolicy.isQuarantined(file))
    }

    @Test func missingAndNonFileURLsAreNotQuarantined() {
        #expect(!RemoteContentPolicy.isQuarantined(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).md")))
        #expect(!RemoteContentPolicy.isQuarantined(URL(string: "https://example.com/a.md")!))
    }

    // MARK: Page message

    @Test func remoteCountMessage() {
        #expect(RemoteContentPolicy.remoteCount(fromMessage: ["type": "remote-content", "count": 3]) == 3)
        #expect(RemoteContentPolicy.remoteCount(fromMessage: ["type": "remote-content", "count": NSNumber(value: 0)]) == 0)
        #expect(RemoteContentPolicy.remoteCount(fromMessage: ["type": "remote-content", "count": -1]) == 0)
        #expect(RemoteContentPolicy.remoteCount(fromMessage: ["type": "remote-content"]) == 0)
        #expect(RemoteContentPolicy.remoteCount(fromMessage: ["type": "rendered"]) == nil)
        #expect(RemoteContentPolicy.remoteCount(fromMessage: "remote-content") == nil)
        // Not one of the frozen PreviewMessage cases.
        #expect(PreviewMessage(body: ["type": "remote-content", "count": 1]) == nil)
    }

    // MARK: Rule list

    private func rules() throws -> [[String: Any]] {
        let data = Data(RemoteContentPolicy.ruleListJSON.utf8)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    @Test func ruleListIsValidJSONOfBlockRules() throws {
        let list = try rules()
        #expect(list.count == 2)
        for rule in list {
            let trigger = try #require(rule["trigger"] as? [String: Any])
            let action = try #require(rule["action"] as? [String: Any])
            #expect(action["type"] as? String == "block")
            #expect(trigger["url-filter"] as? String == "^https?:")
            #expect(trigger["url-filter-is-case-sensitive"] == nil)   // default: case-insensitive
        }
    }

    @Test func ruleListBlocksSubresourcesButNeverTheTopLevelDocument() throws {
        let list = try rules()
        let subresources = try #require((list[0]["trigger"] as? [String: Any])?["resource-type"] as? [String])
        for type in ["image", "style-sheet", "font", "media", "raw", "script", "svg-document"] {
            #expect(subresources.contains(type), "missing \(type)")
        }
        #expect(!subresources.contains("document"))
        #expect(!subresources.contains("popup"))

        // Documents are blocked only as frames inside the page.
        let frames = try #require(list[1]["trigger"] as? [String: Any])
        #expect(frames["resource-type"] as? [String] == ["document"])
        #expect(frames["load-context"] as? [String] == ["child-frame"])
    }

    @Test func urlFilterMatchesOnlyHTTPAndHTTPS() throws {
        let regex = try NSRegularExpression(pattern: "^https?:", options: [.caseInsensitive])
        func matches(_ s: String) -> Bool {
            regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }
        #expect(matches("http://example.com/a.png"))
        #expect(matches("https://example.com/a.png"))
        #expect(matches("HTTPS://EXAMPLE.COM/A.PNG"))
        #expect(!matches("diptych://app/index.html"))
        #expect(!matches("diptych://doc/images/a.png"))
        #expect(!matches("data:image/png;base64,AAAA"))
        #expect(!matches("file:///Users/me/a.png"))
    }
}
