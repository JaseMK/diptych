import SwiftUI
import DiptychCore

struct ContentView: View {
    @Binding var document: MarkdownDocument
    let fileURL: URL?
    let isEditable: Bool
    @StateObject private var model = WindowModel()

    /// Per-window view mode; empty until the window picks one (then the Settings default is used).
    @SceneStorage("viewMode") private var storedMode: String = ""
    @AppStorage(Preferences.defaultViewMode) private var defaultMode = Preferences.defaultViewModeDefault
    @AppStorage(Preferences.fontSize) private var fontSize = Preferences.fontSizeDefault
    @AppStorage(Preferences.syncScrolling) private var syncScrolling = Preferences.syncScrollingDefault
    @AppStorage(Preferences.spellChecking) private var spellChecking = Preferences.spellCheckingDefault

    var body: some View {
        SplitContainer(editorView: model.editor.view, previewView: model.preview.view, mode: model.viewMode)
            .frame(minWidth: 520, minHeight: 320)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: modeBinding) {
                        Label("Editor", systemImage: "text.alignleft").tag(ViewMode.editor)
                        Label("Split", systemImage: "rectangle.split.2x1").tag(ViewMode.split)
                        Label("Preview", systemImage: "doc.richtext").tag(ViewMode.preview)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .help("Editor, Split or Preview (⌘1, ⌘2, ⌘3)")
                }
            }
            .focusedSceneObject(model)
            .onAppear {
                model.viewMode = ViewMode(rawValue: storedMode) ?? ViewMode(rawValue: defaultMode) ?? .split
                model.attach(text: $document.text, fileURL: fileURL)
                model.applyFontSize(fontSize)
                model.applySpellChecking(spellChecking)
                model.editor.setEditable(isEditable)
                model.sync.isEnabled = syncScrolling
                model.viewModeDidChange(model.viewMode)
            }
            .onChange(of: document.text) { _, newValue in model.documentTextChanged(newValue) }
            .onChange(of: fileURL) { _, newValue in model.fileURLChanged(newValue) }
            .onChange(of: isEditable) { _, newValue in model.editor.setEditable(newValue) }
            .onChange(of: model.viewMode) { _, newMode in
                storedMode = newMode.rawValue
                model.viewModeDidChange(newMode)
            }
            .onChange(of: fontSize) { _, newValue in model.applyFontSize(newValue) }
            .onChange(of: spellChecking) { _, newValue in model.applySpellChecking(newValue) }
            .onChange(of: syncScrolling) { _, newValue in model.applySyncScrolling(newValue) }
    }

    private var modeBinding: Binding<ViewMode> {
        Binding(get: { model.viewMode }, set: { model.setViewMode($0) })
    }
}
