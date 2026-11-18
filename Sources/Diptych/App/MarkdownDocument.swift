import SwiftUI
import UniformTypeIdentifiers
import DiptychCore

extension UTType {
    static let markdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

struct MarkdownDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.markdown, .plainText] }
    static var writableContentTypes: [UTType] { [.markdown, .plainText] }

    /// The text as decoded from disk (line endings untouched).
    var text: String
    /// Line-ending style of the file on disk, re-applied on save.
    private(set) var lineEnding: LineEnding
    /// Encoding of the file on disk, re-used on save when it can represent the text.
    private(set) var encoding: DetectedEncoding

    init(text: String = "") {
        self.text = text
        self.lineEnding = .lf
        self.encoding = .utf8
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoded = TextDecoding.decode(data)
        text = decoded.text
        lineEnding = decoded.lineEnding
        encoding = decoded.encoding
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: TextDecoding.encode(text, as: encoding, lineEnding: lineEnding))
    }
}
