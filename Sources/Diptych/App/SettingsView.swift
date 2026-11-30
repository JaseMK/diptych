import SwiftUI
import DiptychCore

struct SettingsView: View {
    @AppStorage(Preferences.defaultViewMode) private var defaultMode = Preferences.defaultViewModeDefault
    @AppStorage(Preferences.fontSize) private var fontSize = Preferences.fontSizeDefault
    @AppStorage(Preferences.syncScrolling) private var syncScrolling = Preferences.syncScrollingDefault
    @AppStorage(Preferences.spellChecking) private var spellChecking = Preferences.spellCheckingDefault
    @AppStorage(Preferences.autoPair) private var autoPair = Preferences.autoPairDefault
    @AppStorage(Preferences.readingSettings) private var readingJSON = Preferences.readingSettingsDefault
    @AppStorage(Preferences.openInTabs) private var openInTabs = Preferences.openInTabsDefault
    @AppStorage(Preferences.remoteContent) private var remoteContent = Preferences.remoteContentDefault

    private var reading: Binding<ReadingSettings> {
        Binding(get: { Preferences.decodeReadingSettings(readingJSON) },
                set: { readingJSON = Preferences.encodeReadingSettings($0) })
    }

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
            Toggle("Auto-pair brackets and wrap selections", isOn: $autoPair)
            Toggle(isOn: $openInTabs) {
                Text("Open documents in tabs")
                Text("When off, follows System Settings ▸ Desktop & Dock ▸ Prefer tabs when opening documents.")
            }
            // Remote content blocking (PLAN.md §11.2).
            Picker(selection: Binding(get: { RemoteContentSetting(stored: remoteContent).rawValue },
                                      set: { remoteContent = $0 })) {
                Text("Always").tag(RemoteContentSetting.always.rawValue)
                Text("Not in downloaded files").tag(RemoteContentSetting.notInDownloaded.rawValue)
                Text("Never").tag(RemoteContentSetting.never.rawValue)
            } label: {
                Text("Load remote content:")
                Text("Images from the internet. Downloaded files are those saved by a browser, Mail, AirDrop or Messages.")
            }
            .pickerStyle(.menu)

            Section("Preview") {
                StylePicker(style: reading.style)
                Picker("Font:", selection: reading.font) {
                    Text("Style default").tag(ReadingSettings.Font.auto)
                    Text("System").tag(ReadingSettings.Font.system)
                    Text("Serif").tag(ReadingSettings.Font.serif)
                    Text("Monospaced").tag(ReadingSettings.Font.mono)
                }
                Picker("Width:", selection: reading.width) {
                    Text("Narrow").tag(ReadingSettings.Width.narrow)
                    Text("Medium").tag(ReadingSettings.Width.medium)
                    Text("Wide").tag(ReadingSettings.Width.wide)
                    Text("Full").tag(ReadingSettings.Width.full)
                }
                Picker("Colours:", selection: reading.theme) {
                    Text("Automatic").tag(ReadingSettings.Theme.auto)
                    Text("Light").tag(ReadingSettings.Theme.light)
                    Text("Dark").tag(ReadingSettings.Theme.dark)
                    Text("Sepia").tag(ReadingSettings.Theme.sepia)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}
