import SwiftUI
import AppKit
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
    @AppStorage(Preferences.autoPair) private var autoPair = Preferences.autoPairDefault
    @AppStorage(Preferences.showOutline) private var showOutline = Preferences.showOutlineDefault
    @AppStorage(Preferences.showStatusBar) private var showStatusBar = Preferences.showStatusBarDefault
    @AppStorage(Preferences.outlineWidth) private var outlineWidth = Preferences.outlineWidthDefault
    @AppStorage(Preferences.readingSettings) private var readingJSON = Preferences.readingSettingsDefault
    /// This window's Files root, kept so a restored window shows the same folder (PLAN.md §12.2).
    @SceneStorage("folderRoot") private var storedFolderRoot: String = ""

    /// Mirrors `showOutline` (shared by all windows); the split view also changes it when the user drags
    /// the sidebar closed or uses the sidebar button.
    /// (Held by the model: `@State` needs a SwiftUI macro plugin that Command Line Tools lacks.)
    private var outlineVisible: Bool { model.columnVisibility != .detailOnly }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SidebarView(model: model)
                .background(GeometryReader { geo in
                    Color.clear.onChange(of: geo.size.width) { _, width in rememberOutlineWidth(width) }
                })
                .navigationSplitViewColumnWidth(min: Preferences.outlineWidthRange.lowerBound,
                                                ideal: Preferences.clampOutlineWidth(outlineWidth),
                                                max: Preferences.outlineWidthRange.upperBound)
        } detail: {
            VStack(spacing: 0) {
                SplitContainer(editorView: model.editor.view, previewView: model.preview.view,
                               mode: model.viewMode, sidebarVisible: outlineVisible)
                if showStatusBar {
                    Divider()
                    StatusBar(info: model.info)
                }
            }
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
        }
        .onChange(of: showOutline) { _, show in
            let target: NavigationSplitViewVisibility = show ? .all : .detailOnly
            if model.columnVisibility != target { withAnimation { model.columnVisibility = target } }
        }
        .onChange(of: model.columnVisibility) { _, newValue in
            let show = newValue != .detailOnly
            if !show { outlineDidCollapse() }
            if showOutline != show { showOutline = show }
        }
            .focusedSceneObject(model)
            .onAppear {
                model.columnVisibility = showOutline ? .all : .detailOnly
                model.viewMode = ViewMode(rawValue: storedMode) ?? ViewMode(rawValue: defaultMode) ?? .split
                model.attach(text: $document.text, fileURL: fileURL,
                             storedFolderRoot: storedFolderRoot.isEmpty ? nil : URL(fileURLWithPath: storedFolderRoot, isDirectory: true))
                model.applyFontSize(fontSize)
                model.applySpellChecking(spellChecking)
                model.applyAutoPair(autoPair)
                model.editor.setEditable(isEditable)
                model.sync.isEnabled = syncScrolling
                model.applyReadingSettings(Preferences.decodeReadingSettings(readingJSON))
                model.viewModeDidChange(model.viewMode)
                if document.encoding == .utf8Lossy { warnAboutDamagedText() }
            }
            .onChange(of: document.text) { _, newValue in model.documentTextChanged(newValue) }
            .onChange(of: fileURL) { _, newValue in model.fileURLChanged(newValue) }
            .onChange(of: model.folderRoot) { _, newValue in storedFolderRoot = newValue?.path ?? "" }
            .onChange(of: isEditable) { _, newValue in model.editor.setEditable(newValue) }
            .onChange(of: model.viewMode) { _, newMode in
                storedMode = newMode.rawValue
                model.viewModeDidChange(newMode)
            }
            .onChange(of: readingJSON) { _, newValue in model.applyReadingSettings(Preferences.decodeReadingSettings(newValue)) }
            .onChange(of: fontSize) { _, newValue in model.applyFontSize(newValue) }
            .onChange(of: spellChecking) { _, newValue in model.applySpellChecking(newValue) }
            .onChange(of: autoPair) { _, newValue in model.applyAutoPair(newValue) }
            .onChange(of: syncScrolling) { _, newValue in model.applySyncScrolling(newValue) }
    }

    /// The file is mostly UTF-8 but has bytes that are not valid text. They are shown as "�", and
    /// saving would write "�" in their place, so say so before the user edits anything.
    private func warnAboutDamagedText() {
        let name = fileURL?.lastPathComponent ?? "This document"
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(name) contains damaged characters"
            alert.informativeText = "Some bytes in this file are not valid text. They are shown as \u{FFFD}. "
                + "If you save the file, they will be replaced by \u{FFFD} permanently. "
                + "Close without saving if you need to keep the original bytes."
            alert.addButton(withTitle: "OK")
            if let window = model.editor.view.window {
                alert.beginSheetModal(for: window)
            } else {
                alert.runModal()
            }
        }
    }

    /// Saves the width the user drags the outline to, so new windows open with it. The save waits until
    /// the width has settled. Dragging the sidebar closed holds it at the minimum width before it
    /// collapses, so when it collapses from there the width saved before that is put back.
    private func rememberOutlineWidth(_ width: CGFloat) {
        model.pendingOutlineWidthSave?.cancel()
        guard outlineVisible, Preferences.outlineWidthRange.contains(Double(width)) else { return }
        let rounded = Double(width.rounded())
        let model = self.model
        let save = DispatchWorkItem {
            guard model.columnVisibility != .detailOnly else { return }
            let current = UserDefaults.standard.object(forKey: Preferences.outlineWidth) as? Double
                ?? Preferences.outlineWidthDefault
            guard rounded != current else { return }
            if rounded == Preferences.outlineWidthRange.lowerBound {
                // Only a collapse that follows soon after counts as part of the same drag.
                model.outlineWidthBeforeMinimum = current
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { model.outlineWidthBeforeMinimum = nil }
            } else {
                model.outlineWidthBeforeMinimum = nil
            }
            UserDefaults.standard.set(rounded, forKey: Preferences.outlineWidth)
        }
        model.pendingOutlineWidthSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: save)
    }

    /// Called when the outline is hidden: a drag that ended by collapsing it does not count as a width.
    private func outlineDidCollapse() {
        model.pendingOutlineWidthSave?.cancel()
        if let previous = model.outlineWidthBeforeMinimum,
           outlineWidth == Preferences.outlineWidthRange.lowerBound {
            outlineWidth = previous
        }
        model.outlineWidthBeforeMinimum = nil
    }

    private var modeBinding: Binding<ViewMode> {
        Binding(get: { model.viewMode }, set: { model.setViewMode($0) })
    }
}
