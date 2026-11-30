import AppKit
import WebKit
import DiptychCore

// Preview styles (PLAN.md §11.1). The style itself travels with the reading settings
// (`setReadingSettings`); this file adds the reload path and applying a style to the off-screen copy.

extension PreviewController {
    /// The chosen user style's file was saved: the page loads it again without re-rendering the document.
    func reloadUserStyle() {
        guard isReady else { return }   // a page that is still loading reads the file anyway
        webView.evaluateJavaScript("Diptych.reloadUserStyle()", completionHandler: nil)
    }
}

extension OffscreenPreview {
    /// Applies `style` (only the style: font, width and colours are screen-only) and waits until a user
    /// style sheet has loaded, so printed pages and PDFs use it. Failures leave the GitHub look.
    func applyStyle(_ style: StyleID = StyleLibrary.chosenStyle) async {
        guard style != .github else { return }
        let settings: [String: Any] = ["style": style.rawValue]
        _ = try? await webView.callAsyncJavaScript(
            "Diptych.setReadingSettings(s); return await Diptych.styleLoaded()",
            arguments: ["s": settings], contentWorld: .page)
    }
}
