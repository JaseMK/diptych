import SwiftUI
import DiptychCore

/// Settings ▸ Preview ▸ Style (PLAN.md §11.1): the built-in styles, a divider, the user's styles from the
/// Styles folder, then "Open Styles Folder…" (an action, not a style: choosing it keeps the setting).
struct StylePicker: View {
    /// The stored style (`ReadingSettings.style`).
    @Binding var style: String

    private let library = StyleLibrary.shared
    private static let openFolderTag = "\u{0}open-styles-folder"

    var body: some View {
        let selected = StyleID(rawValue: style)
        let userEntries = StyleCatalog.userPickerEntries(available: library.userStyles, selected: selected)
        Picker("Style:", selection: selection(selected)) {
            ForEach(StyleID.builtIns, id: \.rawValue) { id in
                Text(id.displayName).tag(id.rawValue)
            }
            Divider()
            if !userEntries.isEmpty {
                ForEach(userEntries, id: \.style.rawValue) { entry in
                    Text(entry.title).tag(entry.style.rawValue)
                }
                Divider()
            }
            Text("Open Styles Folder…").tag(Self.openFolderTag)
        }
        .onAppear { library.startWatching() }
    }

    /// Shows the parsed style (an unknown value shows as GitHub, like the page); "Open Styles Folder…"
    /// opens the folder and leaves the setting alone.
    private func selection(_ selected: StyleID) -> Binding<String> {
        Binding(get: { selected.rawValue },
                set: { newValue in
                    if newValue == Self.openFolderTag {
                        library.openFolder()
                    } else {
                        style = newValue
                    }
                })
    }
}
