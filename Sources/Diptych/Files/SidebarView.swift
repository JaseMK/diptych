// The left panel (PLAN.md §12.1): Outline and Files tabs.
import SwiftUI
import AppKit
import DiptychCore

struct SidebarView: View {
    @ObservedObject var model: WindowModel
    @AppStorage(Preferences.sidebarTab) private var tab = Preferences.sidebarTabDefault

    private var selected: SidebarTab { SidebarTab(rawValue: tab) ?? .outline }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $tab) {
                Label("Outline", systemImage: "list.bullet.indent")
                    .help("Outline (⌃⌘1)")
                    .tag(SidebarTab.outline.rawValue)
                Label("Files", systemImage: "folder")
                    .help("Files (⌃⌘2)")
                    .tag(SidebarTab.files.rawValue)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            Divider()
            switch selected {
            case .outline:
                OutlineSidebar(info: model.info) { model.jumpToHeading($0) }
            case .files:
                FilesSidebar(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Files

struct FilesSidebar: View {
    @ObservedObject var model: WindowModel

    var body: some View {
        Group {
            if let root = model.folderRoot {
                VStack(spacing: 0) {
                    RootBar(root: root, model: model)
                    Divider()
                    FileTreeContainer(tree: model.fileTree(for: root), model: model)
                }
            } else {
                EmptyFolderMessage(title: "No folder",
                                   detail: "Choose a folder to see its Markdown files here.",
                                   model: model)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files")
    }
}

private struct FileTreeContainer: View {
    @ObservedObject var tree: FileTree
    @ObservedObject var model: WindowModel

    var body: some View {
        if let error = tree.rootError {
            EmptyFolderMessage(title: "Can’t show this folder", detail: error, model: model)
        } else if tree.rootIsEmpty {
            EmptyFolderMessage(title: "No Markdown files", detail: nil, model: model)
        } else {
            FileTreeView(tree: tree, currentFile: model.fileURL,
                         onOpen: { [weak model] url in FolderRoots.shared.open(url, from: model?.folderRoot) },
                         onSetRoot: { [weak model] url in
                             guard let model else { return }
                             FolderRoots.shared.setRoot(url, for: model)
                         })
        }
    }
}

private struct EmptyFolderMessage: View {
    let title: String
    let detail: String?
    let model: WindowModel

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            Button("Choose Folder…") { FolderRoots.shared.chooseFolder(for: model) }
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The root folder's name; its menu goes up a level, to a recent root, or to Choose Folder….
private struct RootBar: View {
    let root: URL
    let model: WindowModel
    /// Observed so the Recent Folders section updates when a root is chosen in any window.
    @ObservedObject private var roots = FolderRoots.shared

    var body: some View {
        Menu {
            let enclosing = FolderRootPolicy.enclosingFolders(of: root)
            if !enclosing.isEmpty {
                Section("Enclosing Folders") {
                    ForEach(enclosing, id: \.path) { folder in
                        // Going up is browsing, not choosing: it isn't added to the recent roots (§12.2).
                        Button(Self.displayName(folder)) { model.setFolderRoot(folder) }
                    }
                }
            }
            let recent = roots.recentRoots.filter {
                $0.standardizedFileURL != root.standardizedFileURL && FolderRootPolicy.folderExists($0)
            }
            if !recent.isEmpty {
                Section("Recent Folders") {
                    ForEach(recent, id: \.path) { folder in
                        Button(Self.displayName(folder)) { FolderRoots.shared.setRoot(folder, for: model) }
                    }
                }
            }
            Divider()
            Button("Choose Folder…") { FolderRoots.shared.chooseFolder(for: model) }
        } label: {
            Label(Self.displayName(root), systemImage: "folder")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .help(root.path)
    }

    static func displayName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path)
    }
}
