import AppKit
import DiptychCore

/// The Quick Open window: a floating, Spotlight-style panel with a search field, a results list and a
/// status line. It only shows things and reports what the user does; `QuickOpenController` decides
/// what to search and opens files.
@MainActor
final class QuickOpenPanel: NSPanel, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let width: CGFloat = 640
    static let rowHeight: CGFloat = 44
    static let maxVisibleRows = 9
    private static let searchHeight: CGFloat = 56
    private static let statusHeight: CGFloat = 26

    var onQueryChange: ((String) -> Void)?
    /// Return was pressed. The controller decides what to open: results may still be ranking.
    var onReturn: (() -> Void)?
    /// A row was double-clicked: open exactly the file the user clicked.
    var onOpen: ((URL) -> Void)?
    var onDismiss: (() -> Void)?

    let searchField = NSTextField()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private var listHeight: NSLayoutConstraint!
    private var results: [QuickOpenResult] = []
    /// The user picked a row with the arrow keys or a click since the query last changed. Only then does
    /// the selection follow that file when new results arrive; otherwise the best match (row 0) is selected.
    private(set) var userMovedSelection = false
    /// Shown as the folder of files directly in the search root.
    var rootName = ""

    var query: String { searchField.stringValue }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false          // the controller closes the panel when the app resigns active
        becomesKeyOnlyIfNeeded = false
        level = .floating
        collectionBehavior = [.transient, .fullScreenAuxiliary, .moveToActiveSpace]
        animationBehavior = .utilityWindow
        delegate = self
        title = "Quick Open"
        setAccessibilityLabel("Quick Open")
        buildContent()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    // MARK: - Layout

    private func buildContent() {
        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        contentView = background

        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        icon.cell?.setAccessibilityElement(false)   // decorative

        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 22, weight: .light)
        searchField.cell?.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.cell?.wraps = false
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search for a Markdown file by name")

        let separator = NSBox()
        separator.boxType = .separator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.rowHeight = Self.rowHeight
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.refusesFirstResponder = true          // typing always goes to the search field
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(clickedRow)
        tableView.doubleAction = #selector(openClickedRow)
        tableView.setAccessibilityLabel("Matching files")

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center

        let statusSeparator = NSBox()
        statusSeparator.boxType = .separator
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for view in [icon, searchField, separator, scrollView, emptyLabel, statusSeparator, statusLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        listHeight = scrollView.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            icon.centerYAnchor.constraint(equalTo: background.topAnchor, constant: Self.searchHeight / 2),
            icon.widthAnchor.constraint(equalToConstant: 22),
            searchField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            searchField.centerYAnchor.constraint(equalTo: icon.centerYAnchor),

            separator.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.searchHeight),
            separator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: background.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            listHeight,

            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            emptyLabel.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),

            statusSeparator.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            statusSeparator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            statusSeparator.trailingAnchor.constraint(equalTo: background.trailingAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -18),
            statusLabel.centerYAnchor.constraint(equalTo: statusSeparator.bottomAnchor, constant: Self.statusHeight / 2),
        ])
    }

    /// The panel height for the current number of rows (the top edge stays put when it changes).
    private var contentHeight: CGFloat {
        Self.searchHeight + 1 + listHeight.constant + 1 + Self.statusHeight
    }

    private func updateHeight() {
        let rows = min(results.count, Self.maxVisibleRows)
        listHeight.constant = rows == 0 ? Self.rowHeight : CGFloat(rows) * Self.rowHeight + 10
        var frame = self.frame
        let newHeight = frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.width, height: contentHeight)).height
        frame.origin.y += frame.height - newHeight
        frame.size.height = newHeight
        setFrame(frame, display: isVisible)
    }

    /// Places the panel horizontally centred near the top of `window`, or of the main screen.
    func position(over window: NSWindow?) {
        updateHeight()
        let height = frame.height
        let screen = window?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x: CGFloat, top: CGFloat
        if let window, window.isVisible {
            x = window.frame.midX - Self.width / 2
            top = window.frame.maxY - min(100, window.frame.height * 0.15)
        } else {
            x = visible.midX - Self.width / 2
            top = visible.maxY - visible.height * 0.18
        }
        x = min(max(x, visible.minX + 8), visible.maxX - Self.width - 8)
        top = min(max(top, visible.minY + height + 8), visible.maxY - 8)
        setFrame(NSRect(x: x, y: top - height, width: Self.width, height: height), display: false)
    }

    // MARK: - Content

    func setPlaceholder(_ text: String) {
        searchField.placeholderString = text
    }

    func setStatus(_ text: String) {
        statusLabel.stringValue = text
        statusLabel.setAccessibilityLabel(text)
    }

    func setEmptyMessage(_ text: String) {
        emptyLabel.stringValue = text
    }

    /// Empties the list (before the panel is shown again, so no rows from last time can be opened).
    func reset() {
        results = []
        userMovedSelection = false
        tableView.reloadData()
        emptyLabel.isHidden = false
        updateHeight()
    }

    /// Replaces the results. If the user moved the selection, that file stays selected while it is still
    /// listed; otherwise the first (best) row is selected.
    func show(_ newResults: [QuickOpenResult]) {
        let selectedURL = userMovedSelection ? selectedResult?.item.url : nil
        results = newResults
        tableView.reloadData()
        emptyLabel.isHidden = !results.isEmpty
        updateHeight()
        let row = selectedURL.flatMap { url in results.firstIndex { $0.item.url == url } } ?? 0
        select(row: results.isEmpty ? -1 : row, announce: false)
    }

    var selectedURL: URL? { selectedResult?.item.url }

    private var selectedResult: QuickOpenResult? {
        let row = tableView.selectedRow
        return results.indices.contains(row) ? results[row] : nil
    }

    private func select(row: Int, announce: Bool) {
        guard results.indices.contains(row) else {
            tableView.deselectAll(nil)
            return
        }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        if announce {
            // The search field keeps focus, so tell VoiceOver which file is now selected.
            NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
                .announcement: QuickOpenCellView.accessibilityText(for: results[row].item, rootName: rootName),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        userMovedSelection = true
        let current = tableView.selectedRow < 0 ? (delta > 0 ? -1 : results.count) : tableView.selectedRow
        select(row: min(max(current + delta, 0), results.count - 1), announce: true)
    }

    @objc private func clickedRow() {
        if results.indices.contains(tableView.clickedRow) { userMovedSelection = true }
    }

    @objc private func openClickedRow() {
        let row = tableView.clickedRow
        guard results.indices.contains(row) else { return }
        onOpen?(results[row].item.url)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        userMovedSelection = false
        onQueryChange?(searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): moveSelection(by: -Self.maxVisibleRows)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): moveSelection(by: Self.maxVisibleRows)
        case #selector(NSResponder.insertNewline(_:)): onReturn?()
        case #selector(NSResponder.cancelOperation(_:)): onDismiss?()
        default: return false
        }
        return true
    }

    // MARK: - NSWindowDelegate

    /// Clicking another window of the app closes the panel. (Switching to another app closes it too:
    /// `QuickOpenController` watches for the app resigning active.)
    func windowDidResignKey(_ notification: Notification) {
        if NSApp.isActive { onDismiss?() }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("QuickOpenCell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? QuickOpenCellView ?? {
            let cell = QuickOpenCellView()
            cell.identifier = id
            return cell
        }()
        cell.configure(results[row], rootName: rootName)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        QuickOpenRowView()
    }
}

/// Always draws the selection in the accent colour, although the table never has keyboard focus.
private final class QuickOpenRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}

/// One result: an icon, the file name in bold with the matched letters highlighted, and the folder below.
@MainActor
final class QuickOpenCellView: NSTableCellView {
    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "")
    private var result: QuickOpenResult?
    private var rootName = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        icon.setAccessibilityElement(false)
        nameLabel.lineBreakMode = .byTruncatingTail
        folderLabel.lineBreakMode = .byTruncatingMiddle
        for label in [nameLabel, folderLabel] {
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setAccessibilityElement(false)
        }
        for view in [icon, nameLabel, folderLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            nameLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            nameLabel.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            folderLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            folderLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            folderLabel.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
        setAccessibilityElement(true)
    }

    /// VoiceOver reads the cell's label ("notes.md, in docs, recent document"); the icon and the two
    /// text fields inside it would only repeat it.
    override func accessibilityChildren() -> [Any]? { [] }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func accessibilityText(for item: QuickOpenItem, rootName: String) -> String {
        var text = item.name
        let folder = item.folder.isEmpty ? rootName : item.folder
        if !folder.isEmpty { text += ", in \(folder)" }
        if item.isRecent { text += ", recent document" }
        return text
    }

    func configure(_ result: QuickOpenResult, rootName: String) {
        self.result = result
        self.rootName = rootName
        let symbol = result.item.isRecent ? "clock" : "doc.text"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        setAccessibilityLabel(Self.accessibilityText(for: result.item, rootName: rootName))
        restyle()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { restyle() }
    }

    private func restyle() {
        guard let result else { return }
        let selected = backgroundStyle == .emphasized
        icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor

        let nameFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        let name = NSMutableAttributedString(string: result.item.name, attributes: [
            .font: nameFont,
            .paragraphStyle: Self.paragraphStyle(.byTruncatingTail),
            .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor,
        ])
        highlight(name, result.match.nameRanges, selected: selected, font: .systemFont(ofSize: 14, weight: .heavy))
        nameLabel.attributedStringValue = name

        // Files directly in the search root show the root's name (not highlighted: it isn't matched).
        let folderText = result.item.folder.isEmpty ? rootName : result.item.folder
        let folder = NSMutableAttributedString(string: folderText, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5),
            .paragraphStyle: Self.paragraphStyle(.byTruncatingMiddle),
            .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.8)
                                       : NSColor.secondaryLabelColor,
        ])
        if !result.item.folder.isEmpty {
            highlight(folder, result.match.folderRanges, selected: selected, font: .systemFont(ofSize: 11.5, weight: .semibold))
        }
        folderLabel.attributedStringValue = folder
    }

    /// Attributed strings ignore the label's own line-break mode, so each one carries it.
    private static func paragraphStyle(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = mode
        return style
    }

    /// Matched letters: accent-coloured and underlined; on the selection they stay white, underlined and heavier.
    private func highlight(_ text: NSMutableAttributedString, _ ranges: [NSRange], selected: Bool, font: NSFont) {
        let length = text.length
        for range in ranges where NSMaxRange(range) <= length {
            text.addAttributes([
                .font: font,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : NSColor.controlAccentColor,
            ], range: range)
        }
    }
}
