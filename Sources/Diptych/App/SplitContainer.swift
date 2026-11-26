import SwiftUI
import AppKit
import DiptychCore

/// Hosts the editor and preview NSViews side by side in an NSSplitViewController.
/// Both views stay in the hierarchy in every mode; a collapsed pane is hidden, not removed.
struct SplitContainer: NSViewControllerRepresentable {
    let editorView: NSView
    let previewView: NSView
    let mode: ViewMode
    /// Whether the outline sidebar is shown next to the split view (it narrows the container).
    var sidebarVisible = false

    func makeNSViewController(context: Context) -> DiptychSplitViewController {
        let vc = DiptychSplitViewController(editorView: editorView, previewView: previewView)
        vc.sidebarVisible = sidebarVisible
        vc.apply(mode: mode, animated: false)
        return vc
    }

    func updateNSViewController(_ vc: DiptychSplitViewController, context: Context) {
        vc.setSidebarVisible(sidebarVisible)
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
        // No autosaveName: NSSplitView's autosave also restores *collapsed* state, which fights
        // ViewMode. Only the editor/preview width ratio is remembered (see below).
    }

    private static let ratioKey = "DiptychSplitRatio"
    private var restoredRatio = false

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !restoredRatio else { return }
        restoredRatio = true
        // Re-assert the mode in case anything changed collapse state during window restoration.
        if let mode = appliedMode {
            editorItem.isCollapsed = mode == .preview
            previewItem.isCollapsed = mode == .editor
        }
        applySavedRatio()
        // A window that joins a tab group is resized to the group's frame just after it appears
        // (with the tab bar's + button, for example). Keep applying the ratio to width changes
        // for a moment, until the window has settled.
        settlingUntil = CACurrentMediaTime() + 0.5
    }

    /// Until this time, a change in the split view's width re-applies the remembered ratio.
    private var settlingUntil: CFTimeInterval = 0

    private func applySavedRatio() {
        guard !editorItem.isCollapsed, !previewItem.isCollapsed else { return }
        let width = splitView.bounds.width
        guard width > 2 * Self.minimumPaneWidth else { return }
        let stored = UserDefaults.standard.double(forKey: Self.ratioKey)
        let ratio = (0.2...0.8).contains(stored) ? stored : 0.5
        splitView.setPosition((width * ratio).rounded(), ofDividerAt: 0)
    }

    /// Width of the split view when the subviews last changed size.
    private var lastWidth: CGFloat = 0

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        let width = splitView.bounds.width
        // Only a divider drag (same overall width) expresses a preferred ratio. When the whole split
        // changes width (window resize, outline sidebar sliding or being resized) the panes'
        // widths are incidental, so leave the stored ratio alone.
        let containerResized = abs(width - lastWidth) > 0.5
        lastWidth = width
        if containerResized, CACurrentMediaTime() < settlingUntil, !isTransitioning {
            DispatchQueue.main.async { [weak self] in self?.applySavedRatio() }   // not mid-layout
        }
        guard !containerResized else { return }
        guard restoredRatio, !isTransitioning, !editorItem.isCollapsed, !previewItem.isCollapsed else { return }
        guard width > 0 else { return }
        UserDefaults.standard.set(Double(editorItem.viewController.view.frame.width / width), forKey: Self.ratioKey)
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

        // Pane widths are transitional while collapsing/expanding: don't record them as the ratio,
        // and restore the remembered ratio once a return to Split has settled.
        guard !first else { return }
        isTransitioning = true
        transitionGeneration += 1
        let generation = transitionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + (animate ? 0.3 : 0)) { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            if mode == .split { self.applySavedRatio() }
            self.isTransitioning = false
        }
    }

    private var isTransitioning = false
    private var transitionGeneration = 0
    fileprivate(set) var sidebarVisible = false

    /// The outline sidebar appearing or disappearing resizes this view without the user touching the
    /// divider: don't record the resulting widths as the ratio, and put the remembered ratio back.
    func setSidebarVisible(_ visible: Bool) {
        guard visible != sidebarVisible else { return }
        sidebarVisible = visible
        guard restoredRatio else { return }
        isTransitioning = true
        transitionGeneration += 1
        let generation = transitionGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in   // after the sidebar slide
            guard let self, self.transitionGeneration == generation else { return }
            if self.appliedMode == .split { self.applySavedRatio() }
            self.isTransitioning = false
        }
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
