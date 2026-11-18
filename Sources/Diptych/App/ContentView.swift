// PHASE 0 STUB — workstream D replaces the HStack with SplitContainer, adds toolbar and commands.
import SwiftUI
import DiptychCore

struct ContentView: View {
    @Binding var document: MarkdownDocument
    let fileURL: URL?
    @StateObject private var model = WindowModel()

    var body: some View {
        HStack(spacing: 0) {
            HostedView(view: model.editor.view)
            Divider()
            HostedView(view: model.preview.view)
        }
        .frame(minWidth: 700, minHeight: 400)
        .onAppear { model.attach(text: $document.text, fileURL: fileURL) }
        .onChange(of: document.text) { _, newValue in model.documentTextChanged(newValue) }
        .onChange(of: fileURL) { _, newValue in model.fileURLChanged(newValue) }
    }
}

/// Hosts an existing AppKit view without recreating it.
struct HostedView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
