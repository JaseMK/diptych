import Foundation
import Testing
@testable import DiptychCore

@Suite struct ExportPaperSizeTests {
    @Test func regionsChoosePaper() {
        #expect(PaperSize.forRegion("US") == .letter)
        #expect(PaperSize.forRegion("ca") == .letter)
        #expect(PaperSize.forRegion("GB") == .a4)
        #expect(PaperSize.forRegion("DE") == .a4)
        #expect(PaperSize.forRegion(nil) == .a4)
        #expect(PaperSize.forRegion("") == .a4)
    }

    @Test func marginIs18mm() {
        #expect(abs(PaperSize.exportMargin - 51.02) < 0.01)
        // Printable area stays positive on both papers.
        #expect(PaperSize.a4.width - 2 * PaperSize.exportMargin > 400)
        #expect(PaperSize.letter.height - 2 * PaperSize.exportMargin > 600)
    }
}
