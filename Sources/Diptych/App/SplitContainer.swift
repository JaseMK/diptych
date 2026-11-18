import SwiftUI
import AppKit
import DiptychCore

/// Hosts the editor and preview NSViews side by side in an NSSplitViewController.
/// Both views stay in the hierarchy in every mode; a collapsed pane is hidden, not removed.
struct SplitContainer: NSViewControllerRepresentable {
    let editorView: NSView
    let previewView: NSView
    let mode: ViewMode

    func makeNSViewController(context: Context) -> DiptychSplitViewController {
        let vc = DiptychSplitViewController(editorView: editorView, previewView: previewView)
        vc.apply(mode: mode, animated: false)
        return vc
    }

    func updateNSViewController(_ vc: DiptychSplitViewController, context: Context) {
        vc.apply(mode: mode, animated: true)
    }
}

@MainActor
final class DiptychSplitViewController: NSSplitViewController {
    static let minimumPaneWidth: CGFloat = 240
    private let editorItem: NSSplitViewItem
    private let previewItem: NSSplitViewItem
    private var appliedMode: ViewMode?

    init(editorView: NSView, previewView: NSView) {
        editorItem = NSSplitViewItem(viewController: PaneViewController(hosting: editorView))
        previewItem = NSSplitViewItem(viewController: PaneViewController(hosting: previewView))
        super.init(nibName: nil, bundle: nil)

        for item in [editorItem, previewItem] {
            item.minimumThickness = Self.minimumPaneWidth
            item.canCollapse = false   // collapsing is driven by ViewMode, not by dragging
            item.holdingPriority = .defaultLow
        }
        editorItem.holdingPriority = .init(251)  // the preview absorbs window resizes first
        addSplitViewItem(editorItem)
        addSplitViewItem(previewItem)

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.autosaveName = "DiptychMainSplit"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(mode: ViewMode, animated: Bool) {
        guard mode != appliedMode else { return }
        let first = appliedMode == nil
        appliedMode = mode

        let editorCollapsed = mode == .preview
        let previewCollapsed = mode == .editor
        let animate = animated && !first

        // Never collapse both at once, and expand first so a pane is always visible.
        if !editorCollapsed { set(editorItem, collapsed: false, animated: animate) }
        if !previewCollapsed { set(previewItem, collapsed: false, animated: animate) }
        if editorCollapsed { set(editorItem, collapsed: true, animated: animate) }
        if previewCollapsed { set(previewItem, collapsed: true, animated: animate) }
    }

    private func set(_ item: NSSplitViewItem, collapsed: Bool, animated: Bool) {
        guard item.isCollapsed != collapsed else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                ctx.allowsImplicitAnimation = true
                item.animator().isCollapsed = collapsed
            }
        } else {
            item.isCollapsed = collapsed
        }
    }
}

/// A plain view controller whose view is an existing, long-lived AppKit view.
@MainActor
private final class PaneViewController: NSViewController {
    private let hosted: NSView

    init(hosting view: NSView) {
        hosted = view
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        hosted.translatesAutoresizingMaskIntoConstraints = true
        view = hosted
    }
}
