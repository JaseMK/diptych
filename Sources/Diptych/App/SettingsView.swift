import SwiftUI
import DiptychCore

struct SettingsView: View {
    @AppStorage(Preferences.defaultViewMode) private var defaultMode = Preferences.defaultViewModeDefault
    @AppStorage(Preferences.fontSize) private var fontSize = Preferences.fontSizeDefault
    @AppStorage(Preferences.syncScrolling) private var syncScrolling = Preferences.syncScrollingDefault
    @AppStorage(Preferences.spellChecking) private var spellChecking = Preferences.spellCheckingDefault

    var body: some View {
        Form {
            Picker("Open files in:", selection: $defaultMode) {
                Text("Split").tag(ViewMode.split.rawValue)
                Text("Preview only").tag(ViewMode.preview.rawValue)
                Text("Editor only").tag(ViewMode.editor.rawValue)
            }
            .pickerStyle(.menu)

            LabeledContent("Editor font size:") {
                HStack {
                    Slider(value: $fontSize, in: Preferences.fontSizeRange, step: 1)
                        .frame(width: 160)
                    Text("\(Int(fontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }

            Toggle("Sync scrolling between editor and preview", isOn: $syncScrolling)
            Toggle("Check spelling while typing", isOn: $spellChecking)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
