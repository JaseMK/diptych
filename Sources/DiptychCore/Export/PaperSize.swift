import Foundation

/// Page geometry for PDF export (all values in PostScript points, 1/72 inch).
public struct PaperSize: Equatable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public static let a4 = PaperSize(width: 595.28, height: 841.89)
    public static let letter = PaperSize(width: 612, height: 792)

    /// Regions that use US Letter rather than A4 as their default paper.
    private static let letterRegions: Set<String> = [
        "US", "CA", "MX", "PH", "CL", "CO", "VE", "CR", "GT", "DO", "PR", "PA", "SV", "HN", "NI", "BZ",
    ]

    /// Letter for the Americas and the Philippines, A4 everywhere else (including an unknown region).
    public static func forRegion(_ regionCode: String?) -> PaperSize {
        guard let code = regionCode?.uppercased(), letterRegions.contains(code) else { return .a4 }
        return .letter
    }

    /// 18 mm, the page margin used for PDF export.
    public static let exportMargin: Double = 18.0 / 25.4 * 72.0
}
