import Foundation

/// Pure helpers for pasted and dropped images and files: file names, relative paths, Markdown snippets.
public enum ImageAssets {
    /// Extensions (lowercase) treated as images when a file is dropped.
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif", "tif", "tiff", "bmp", "avif", "ico",
    ]

    public static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// `<docname>-image-<yyyyMMdd-HHmmss>.<ext>`
    public static func pastedImageName(documentName: String, date: Date, fileExtension: String = "png",
                                       timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = documentName.isEmpty ? "image" : documentName
        return "\(base)-image-\(formatter.string(from: date)).\(fileExtension)"
    }

    /// `name` itself if it is free, else `name-2.ext`, `name-3.ext`, … (the suffix goes before the extension).
    public static func uniqueName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }

    /// The path of `file` relative to the directory `folder`, `/`-separated and not percent-encoded.
    public static func relativePath(from folder: URL, to file: URL) -> String {
        let base = folder.standardizedFileURL.pathComponents
        let target = file.standardizedFileURL.pathComponents
        var common = 0
        while common < base.count, common < target.count, base[common] == target[common] { common += 1 }
        let ups = Array(repeating: "..", count: base.count - common)
        return (ups + target[common...]).joined(separator: "/")
    }

    /// Makes a path safe as a Markdown link destination: spaces become `%20`, and parentheses, angle
    /// brackets, `%`, `#` and `?` are escaped too.
    public static func escapeDestination(_ path: String) -> String {
        var out = ""
        for ch in path {
            switch ch {
            case " ": out += "%20"
            case "(": out += "%28"
            case ")": out += "%29"
            case "<": out += "%3C"
            case ">": out += "%3E"
            case "%": out += "%25"
            case "#": out += "%23"
            case "?": out += "%3F"
            default: out.append(ch)
            }
        }
        return out
    }

    /// `![](relative%20path)`
    public static func imageMarkdown(relativePath: String) -> String {
        "![](" + escapeDestination(relativePath) + ")"
    }

    /// `[name](relative%20path)`; brackets in the name are escaped.
    public static func linkMarkdown(name: String, relativePath: String) -> String {
        let label = name.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[" + label + "](" + escapeDestination(relativePath) + ")"
    }
}
