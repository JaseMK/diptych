import SwiftUI
import UniformTypeIdentifiers
import DiptychCore

extension UTType {
    static let markdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

struct MarkdownDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.markdown, .plainText] }
    static var writableContentTypes: [UTType] { [.markdown] }

    /// The text as decoded from disk (line endings untouched).
    var text: String
    /// Line-ending style of the file on disk, re-applied on save.
    private(set) var lineEnding: LineEnding
    private(set) var hadBOM: Bool

    init(text: String = "") {
        self.text = text
        self.lineEnding = .lf
        self.hadBOM = false
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoded = TextDecoding.decode(data)
        text = decoded.text
        lineEnding = decoded.lineEnding
        hadBOM = decoded.encoding == .utf8WithBOM
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: TextDecoding.encode(text, lineEnding: lineEnding, writeBOM: hadBOM))
    }
}
