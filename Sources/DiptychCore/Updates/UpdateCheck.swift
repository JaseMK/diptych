import Foundation

/// The pure part of Diptych ▸ Check for Updates…: reading GitHub's "latest release" reply and comparing
/// versions. The check only runs when the user asks; nothing is downloaded or installed (PLAN.md §10.5).
public enum UpdateCheck {
    /// GitHub's latest published release (drafts and pre-releases are never "latest").
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/JaseMK/diptych/releases/latest")!
    /// Where to send people when the check can't be made.
    public static let releasesPageURL = URL(string: "https://github.com/JaseMK/diptych/releases")!

    public struct Release: Sendable, Equatable {
        /// The version from the tag, without the leading "v" (e.g. "1.5.0").
        public var version: String
        /// The release's page on GitHub, with its notes and download.
        public var pageURL: URL

        public init(version: String, pageURL: URL) {
            self.version = version
            self.pageURL = pageURL
        }
    }

    public enum Outcome: Sendable, Equatable {
        /// The running version is the latest release.
        case upToDate
        /// A newer release is out.
        case updateAvailable(Release)
        /// The running version is newer than the latest release (a development build).
        case newerThanLatest(Release)
    }

    public enum ParseError: Error, Equatable {
        case notARelease
    }

    /// Reads GitHub's JSON reply for the latest release: `tag_name` and `html_url`.
    public static func parseLatestRelease(_ data: Data) throws -> Release {
        struct Reply: Decodable {
            var tag_name: String
            var html_url: String
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              let page = URL(string: reply.html_url), let version = normalizedVersion(reply.tag_name) else {
            throw ParseError.notARelease
        }
        return Release(version: version, pageURL: page)
    }

    public static func outcome(currentVersion: String, latest: Release) -> Outcome {
        switch compareVersions(currentVersion, latest.version) {
        case .orderedAscending: return .updateAvailable(latest)
        case .orderedSame: return .upToDate
        case .orderedDescending: return .newerThanLatest(latest)
        }
    }

    /// "v1.5.0" → "1.5.0". Nil unless it starts with a number (after an optional "v").
    public static func normalizedVersion(_ tag: String) -> String? {
        var text = tag.trimmingCharacters(in: .whitespaces)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        guard let first = text.first, first.isNumber else { return nil }
        return text
    }

    /// Compares dotted versions numerically: "1.10" is newer than "1.9", and "1.5" equals "1.5.0". Anything
    /// after the numbers ("1.6.0-beta", "1.5.0 (3)") is ignored.
    public static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let x = numbers(a), y = numbers(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func numbers(_ version: String) -> [Int] {
        let text = normalizedVersion(version) ?? version
        var parts: [Int] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, let value = Int(digits) else { break }
            parts.append(value)
            if digits.count < part.count { break }   // "0-beta": keep 0, stop there
        }
        return parts
    }
}
