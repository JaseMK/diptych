import Foundation

/// A preview style (PLAN.md §11.1), as stored in `ReadingSettings.style`.
///
/// - `github`: today's look; it has no style sheet of its own.
/// - `academic`, `book`: built in, `Resources/preview/styles/<id>.css`, every rule scoped by
///   `html[data-style="<id>"]`.
/// - `user(fileName:)`: a `*.css` file in the user's Styles folder, stored as `"user:<file name>"` (the file
///   name keeps its extension, so it maps to exactly one file).
public enum StyleID: Hashable, Sendable {
    case github, academic, book
    case user(fileName: String)

    public static let userPrefix = "user:"

    /// The built-in styles, in picker order.
    public static let builtIns: [StyleID] = [.github, .academic, .book]

    /// Parses a stored value. Anything unknown or malformed is GitHub, so a bad setting never breaks the page.
    public init(rawValue: String) {
        switch rawValue {
        case "github": self = .github
        case "academic": self = .academic
        case "book": self = .book
        default:
            if rawValue.hasPrefix(Self.userPrefix) {
                let name = String(rawValue.dropFirst(Self.userPrefix.count))
                if StyleCatalog.isUserStyleFileName(name) {
                    self = .user(fileName: name)
                    return
                }
            }
            self = .github
        }
    }

    /// The stored form: `"github"`, `"academic"`, `"book"` or `"user:<file name>"`.
    public var rawValue: String {
        switch self {
        case .github: return "github"
        case .academic: return "academic"
        case .book: return "book"
        case .user(let fileName): return Self.userPrefix + fileName
        }
    }

    /// The value of `data-style` on `<html>`: the built-in id, or `"user"` for any user style.
    public var dataStyleAttribute: String {
        if case .user = self { return "user" }
        return rawValue
    }

    /// The file name of a user style; nil for built-in styles.
    public var userFileName: String? {
        if case .user(let name) = self { return name }
        return nil
    }

    /// The bundled style sheet, relative to the `preview` resources folder; nil for GitHub and user styles.
    public var builtInStylesheetPath: String? {
        switch self {
        case .academic, .book: return "styles/\(rawValue).css"
        case .github, .user: return nil
        }
    }

    /// The name shown in the Style picker.
    public var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .academic: return "Academic"
        case .book: return "Book"
        case .user(let name): return StyleCatalog.displayName(forFileName: name)
        }
    }
}

/// Pure logic behind custom styles: listing the Styles folder and building the picker.
public enum StyleCatalog {
    /// The user's styles folder inside Application Support (`~/Library/Application Support/Diptych/Styles`).
    public static func stylesFolder(applicationSupport: URL) -> URL {
        applicationSupport
            .appendingPathComponent("Diptych", isDirectory: true)
            .appendingPathComponent("Styles", isDirectory: true)
    }

    /// Whether a file name (no folders) can be a user style: `*.css` (any case), with a name before the
    /// extension, not hidden, and no path separators or NUL.
    public static func isUserStyleFileName(_ name: String) -> Bool {
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        return ext.lowercased() == "css" && !base.isEmpty
    }

    /// The picker name of a user style: the file name without `.css`.
    public static func displayName(forFileName name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// The user styles among `fileNames` (the folder's entries), sorted the way Finder sorts names.
    public static func userStyles(fileNames: [String]) -> [StyleID] {
        fileNames
            .filter(isUserStyleFileName)
            .sorted { lhs, rhs in
                let order = displayName(forFileName: lhs).localizedStandardCompare(displayName(forFileName: rhs))
                return order == .orderedSame ? lhs < rhs : order == .orderedAscending
            }
            .map { StyleID.user(fileName: $0) }
    }

    /// The sample styles to copy into the Styles folder (PLAN.md §11.4): the bundled samples that have not been
    /// offered before and that the folder has no file of the same name for (compared ignoring case, like the
    /// file system). A sample the user deleted is never offered again, and no file is ever overwritten.
    public static func samplesToInstall(available: [String], alreadyOffered: Set<String>, existing: [String]) -> [String] {
        let offered = Set(alreadyOffered.map { $0.lowercased() })
        let present = Set(existing.map { $0.lowercased() })
        return available
            .filter(isUserStyleFileName)
            .filter { !offered.contains($0.lowercased()) && !present.contains($0.lowercased()) }
            .sorted()
    }

    /// The user styles in `folder`: regular files only (symbolic links to files count). An absent or
    /// unreadable folder has none.
    public static func userStyles(in folder: URL, fileManager: FileManager = .default) -> [StyleID] {
        guard let entries = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                 options: [.skipsHiddenFiles]) else { return [] }
        let names = entries.compactMap { url -> String? in
            let resolved = url.resolvingSymlinksInPath()
            guard (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return url.lastPathComponent
        }
        return userStyles(fileNames: names)
    }

    /// One entry in the Style picker's list of user styles.
    public struct PickerEntry: Equatable, Sendable {
        public var style: StyleID
        public var title: String
        /// The chosen user style's file is not in the folder (it keeps its place so the setting is not lost).
        public var isMissing: Bool
    }

    /// The user-style part of the picker: every style in the folder, plus the chosen one marked as missing
    /// when its file has gone (the page falls back to GitHub until the file returns).
    public static func userPickerEntries(available: [StyleID], selected: StyleID) -> [PickerEntry] {
        var entries = available.map { PickerEntry(style: $0, title: $0.displayName, isMissing: false) }
        if case .user = selected, !available.contains(selected) {
            entries.append(PickerEntry(style: selected, title: "\(selected.displayName) (missing)", isMissing: true))
        }
        return entries
    }
}
