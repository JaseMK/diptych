import Foundation

/// Decisions about the editor/preview divider in Split view, kept free of AppKit so they can be
/// tested. The app remembers one ratio (the editor's share of the split view's width) for all
/// windows, and only the user dragging the divider may change it.
public enum SplitRatioPolicy {
    /// The ratio used when nothing (or nothing sensible) has been saved yet.
    public static let defaultRatio = 0.5
    /// Ratios outside this range are not remembered as such, so a window never opens with one pane
    /// squeezed against its minimum width.
    public static let rememberedRange: ClosedRange<Double> = 0.2...0.8

    /// The ratio a window should apply, given the stored value (0 when nothing was ever stored).
    public static func ratioToApply(stored: Double) -> Double {
        rememberedRange.contains(stored) ? stored : defaultRatio
    }

    /// The ratio to save after the panes changed size, or nil to leave the saved one alone.
    ///
    /// Only a divider drag by the user expresses a preferred ratio. Everything else that resizes the
    /// panes is caused by the window: the versions browser shrinking it, full screen, a new tab
    /// taking its group's frame, zoom, the outline sidebar, a pane collapsing or expanding. Those
    /// can redistribute the panes without changing the split view's overall width (a pane is
    /// pushed against its minimum width, for example), so an unchanged width alone is not a drag.
    ///
    /// - Parameters:
    ///   - editorWidth: The editor pane's width after the change.
    ///   - splitWidth: The split view's width after the change.
    ///   - splitWidthChanged: Whether the split view's width differs from the last change.
    ///   - userIsDraggingDivider: Whether the change happened while the user was dragging the divider.
    ///   - isTransitioning: Whether a mode change or the outline sidebar is still animating.
    ///   - bothPanesVisible: Whether the window is in Split view (neither pane collapsed).
    public static func ratioToSave(editorWidth: Double, splitWidth: Double, splitWidthChanged: Bool,
                                   userIsDraggingDivider: Bool, isTransitioning: Bool,
                                   bothPanesVisible: Bool) -> Double? {
        guard userIsDraggingDivider, !splitWidthChanged, !isTransitioning, bothPanesVisible,
              splitWidth > 0, editorWidth >= 0 else { return nil }
        let ratio = editorWidth / splitWidth
        // A drag to a pane's minimum in a wide window can go past the range; remember the nearest
        // ratio that will be applied rather than one that would fall back to the default.
        return min(max(ratio, rememberedRange.lowerBound), rememberedRange.upperBound)
    }

    /// Whether to put the saved ratio back after the split view's width changed. A window that has
    /// just appeared is still settling (a new tab is resized to its group's frame, for example), so
    /// width changes then re-apply the ratio; later ones leave the panes as the window resized them.
    public static func shouldReapplyAfterResize(splitWidthChanged: Bool, isSettling: Bool,
                                                isTransitioning: Bool) -> Bool {
        splitWidthChanged && isSettling && !isTransitioning
    }
}
