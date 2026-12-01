// The Files sidebar's tree (PLAN.md §12.3): an NSOutlineView over a shared FileTree. AppKit rather than
// SwiftUI's List/OutlineGroup because it loads children lazily and gives arrow keys, type-to-select and
// Return for free.
import SwiftUI
import AppKit

struct FileTreeView: NSViewRepresentable {
    let tree: FileTree
    /// The window's document, highlighted and revealed.
    let currentFile: URL?
    let onOpen: (URL) -> Void
    let onSetRoot: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = FileOutlineView()
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.indentationPerLevel = 12
        outline.autoresizesOutlineColumn = false
        outline.allowsEmptySelection = true
        outline.allowsMultipleSelection = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.setAccessibilityLabel("Files")

        let coordinator = context.coordinator
        coordinator.outline = outline
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.target = coordinator
        outline.action = #selector(Coordinator.rowClicked(_:))
        outline.onReturn = { [weak coordinator] in coordinator?.openSelected() }
        let menu = NSMenu()
        menu.delegate = coordinator
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onOpen = onOpen
        coordinator.onSetRoot = onSetRoot
        coordinator.show(tree, currentFile: currentFile)
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        weak var outline: NSOutlineView?
        var onOpen: (URL) -> Void = { _ in }
        var onSetRoot: (URL) -> Void = { _ in }

        private var tree: FileTree?
        private var token: UUID?
        private var currentFile: URL?
        private var currentNode: FileTree.Node?
        /// Above zero while the view reloads, expands or collapses rows itself, so the delegate doesn't echo
        /// AppKit's expand and collapse notifications back into the shared tree.
        private var syncDepth = 0
        private func withoutEcho(_ body: () -> Void) {
            syncDepth += 1
            defer { syncDepth -= 1 }
            body()
        }

        func show(_ newTree: FileTree, currentFile file: URL?) {
            if newTree !== tree {
                detach()
                tree = newTree
                token = newTree.observe { [weak self] change in self?.treeChanged(change) }
                currentNode = nil
                currentFile = nil
                withoutEcho { outline?.reloadData() }
                syncExpansion()
            }
            if file?.standardizedFileURL != currentFile?.standardizedFileURL {
                currentFile = file
                reveal()
            }
        }

        func detach() {
            if let token { tree?.removeObserver(token) }
            token = nil
            tree = nil
        }

        // MARK: Tree changes

        /// Reloads what changed, keeping the user's selection (which may be a row they moved to with the
        /// arrow keys, not the current file). The current file is only selected again when it is revealed.
        private func treeChanged(_ change: FileTree.Change) {
            guard let outline else { return }
            let selected = outline.item(atRow: outline.selectedRow) as? FileTree.Node
            withoutEcho {
                switch change {
                case .all:
                    outline.reloadData()
                case .folder(let node):
                    // A folder inside a collapsed one has no row; reload the nearest one that does, so
                    // AppKit doesn't keep its old children for when it is expanded again.
                    var target: FileTree.Node? = node
                    while let item = target, outline.row(forItem: item) < 0 { target = item.parent }
                    if let target, target !== tree?.rootNode {
                        outline.reloadItem(target, reloadChildren: true)
                    } else {
                        outline.reloadData()
                    }
                case .expansion:
                    break
                }
            }
            syncExpansion()
            if let selected, outline.row(forItem: selected) >= 0, outline.item(atRow: outline.selectedRow) as? FileTree.Node !== selected {
                outline.selectRowIndexes([outline.row(forItem: selected)], byExtendingSelection: false)
            }
            // Reveal again only when the current file dropped out of the tree (its folder was re-listed without
            // it, or went), or the whole root was listed again (it may have come back). Not when it is merely in
            // a folder the user collapsed, and not on every change when it isn't in the tree at all (a .txt file).
            guard currentFile != nil else { return }
            if let node = currentNode, !isListed(node) {
                reveal()
            } else if currentNode == nil, case .all = change {
                reveal()
            }
        }

        private func isListed(_ node: FileTree.Node?) -> Bool {
            guard let node, let parent = node.parent else { return false }
            return parent.children?.contains { $0 === node } == true && (parent === tree?.rootNode || isListed(parent))
        }

        /// Expands and collapses rows to match the tree's shared expansion state.
        private func syncExpansion() {
            guard let outline, let tree else { return }
            syncDepth += 1
            defer { syncDepth -= 1 }
            func sync(_ rows: [FileTree.Node]) {
                for node in rows where node.isExpandable {
                    if tree.isExpanded(node) {
                        if !outline.isItemExpanded(node) { outline.expandItem(node) }
                        sync(node.rows)
                    } else if outline.isItemExpanded(node) {
                        outline.collapseItem(node)
                    }
                }
            }
            sync(tree.rootNode.rows)
        }

        private func reveal() {
            guard let tree else { return }
            guard let file = currentFile else {
                currentNode = nil
                outline?.deselectAll(nil)
                return
            }
            tree.reveal(file) { [weak self] node in
                guard let self, self.tree === tree, self.currentFile == file else { return }
                self.currentNode = node
                self.syncExpansion()
                self.selectCurrentFile(scroll: true)
            }
        }

        private func selectCurrentFile(scroll: Bool = false) {
            guard let outline else { return }
            guard let node = currentNode else {
                if outline.selectedRow >= 0, (outline.item(atRow: outline.selectedRow) as? FileTree.Node)?.kind != .folder {
                    outline.deselectAll(nil)
                }
                return
            }
            let row = outline.row(forItem: node)
            guard row >= 0 else { return }
            if outline.selectedRow != row { outline.selectRowIndexes([row], byExtendingSelection: false) }
            if scroll { outline.scrollRowToVisible(row) }
        }

        // MARK: Actions

        @objc func rowClicked(_ sender: Any?) {
            guard let outline, let node = outline.item(atRow: outline.clickedRow) as? FileTree.Node else { return }
            activate(node)
        }

        func openSelected() {
            guard let outline, let node = outline.item(atRow: outline.selectedRow) as? FileTree.Node else { return }
            activate(node)
        }

        private func activate(_ node: FileTree.Node) {
            guard let outline, let tree else { return }
            switch node.kind {
            case .file:
                onOpen(node.openURL)
                // This window keeps showing its own file; the opened one is highlighted in its own window.
                DispatchQueue.main.async { [weak self] in self?.selectCurrentFile() }
            case .folder:
                tree.setExpanded(node, !outline.isItemExpanded(node))
            case .symlinkedFolder, .note:
                break
            }
        }

        // MARK: Data source

        private func rows(of item: Any?) -> [FileTree.Node] {
            if let node = item as? FileTree.Node { return node.rows }
            return tree?.rootNode.rows ?? []
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            rows(of: item).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            rows(of: item)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? FileTree.Node)?.isExpandable ?? false
        }

        // MARK: Delegate

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard syncDepth == 0, let node = notification.userInfo?["NSObject"] as? FileTree.Node else { return }
            tree?.setExpanded(node, true)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard syncDepth == 0, let node = notification.userInfo?["NSObject"] as? FileTree.Node else { return }
            tree?.setExpanded(node, false)
        }

        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? FileTree.Node)?.kind != .note
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? FileTree.Node else { return nil }
            let id = NSUserInterfaceItemIdentifier("FileCell")
            let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? FileCellView ?? FileCellView(identifier: id)
            cell.configure(with: node)
            return cell
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline, let node = outline.item(atRow: outline.clickedRow) as? FileTree.Node,
                  node.kind != .note else { return }
            if node.kind == .file {
                menu.addItem(item("Open", #selector(menuOpen(_:)), node))
                menu.addItem(.separator())
            }
            menu.addItem(item("Reveal in Finder", #selector(menuReveal(_:)), node))
            menu.addItem(item("Copy Path", #selector(menuCopyPath(_:)), node))
            if node.kind != .file {
                menu.addItem(.separator())
                menu.addItem(item("Set as Root", #selector(menuSetRoot(_:)), node))
            }
        }

        private func item(_ title: String, _ action: Selector, _ node: FileTree.Node) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = node
            return item
        }

        @objc private func menuOpen(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FileTree.Node else { return }
            activate(node)
        }

        @objc private func menuReveal(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FileTree.Node else { return }
            NSWorkspace.shared.activateFileViewerSelecting([node.url])
        }

        @objc private func menuCopyPath(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FileTree.Node else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.url.path, forType: .string)
        }

        @objc private func menuSetRoot(_ sender: NSMenuItem) {
            guard let node = sender.representedObject as? FileTree.Node else { return }
            onSetRoot(node.kind == .symlinkedFolder ? node.url.resolvingSymlinksInPath() : node.url)
        }
    }
}

/// Return and Enter open the selected row; everything else is NSOutlineView's own.
final class FileOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Only real modifiers count: keypad Enter carries .numericPad (and fn-Return .function), Caps Lock .capsLock.
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// One row: an icon and a name, truncated in the middle, with the full name as a tooltip.
final class FileCellView: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(icon)
        addSubview(label)
        imageView = icon
        textField = label
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(with node: FileTree.Node) {
        label.stringValue = node.name
        switch node.kind {
        case .folder:
            icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder")
            icon.contentTintColor = .controlAccentColor
            label.textColor = .labelColor
            toolTip = node.name
        case .symlinkedFolder:
            icon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Linked folder")
            icon.contentTintColor = .secondaryLabelColor
            label.textColor = .secondaryLabelColor
            toolTip = "\(node.name) is a link to another folder. Use Set as Root to show it."
        case .file:
            icon.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: "Markdown file")
            icon.contentTintColor = .secondaryLabelColor
            label.textColor = .labelColor
            toolTip = node.name
        case .note:
            icon.image = nil
            label.textColor = .secondaryLabelColor   // tertiary all but vanished on the sidebar's material
            toolTip = nil
        }
        label.font = node.kind == .note
            ? NSFontManager.shared.convert(.systemFont(ofSize: NSFont.systemFontSize), toHaveTrait: .italicFontMask)
            : .systemFont(ofSize: NSFont.systemFontSize)
    }
}
