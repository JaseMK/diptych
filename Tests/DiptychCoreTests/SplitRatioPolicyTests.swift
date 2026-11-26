import Testing
@testable import DiptychCore

@Suite struct SplitRatioPolicyTests {
    private func save(editor: Double, width: Double = 1000, widthChanged: Bool = false,
                      dragging: Bool = true, transitioning: Bool = false, bothVisible: Bool = true) -> Double? {
        SplitRatioPolicy.ratioToSave(editorWidth: editor, splitWidth: width, splitWidthChanged: widthChanged,
                                     userIsDraggingDivider: dragging, isTransitioning: transitioning,
                                     bothPanesVisible: bothVisible)
    }

    @Test func dividerDragSavesTheRatio() {
        #expect(save(editor: 400) == 0.4)
        #expect(save(editor: 650) == 0.65)
    }

    /// Browse All Versions shrinks the window to about 680 pt. The preview gives way first, down to
    /// its 240 pt minimum, then a second pass at the same width squeezes the editor to fit: 439 / 680
    /// = 0.6456, which used to be saved as if the user had dragged the divider.
    @Test func versionsBrowserShrinkIsNotSaved() {
        #expect(save(editor: 439, width: 680, widthChanged: true, dragging: false) == nil)
        #expect(save(editor: 439, width: 680, widthChanged: false, dragging: false) == nil)
    }

    @Test func windowResizesAreNeverSaved() {
        // Full screen, zoom, a tab taking its group's frame: the width changes, nobody is dragging.
        #expect(save(editor: 700, width: 1440, widthChanged: true, dragging: false) == nil)
        // Even a redistribution at an unchanged width is not a drag.
        #expect(save(editor: 700, width: 1440, dragging: false) == nil)
    }

    @Test func widthChangeDuringADragIsNotSaved() {
        #expect(save(editor: 400, widthChanged: true) == nil)
    }

    @Test func transitionsAndCollapsedPanesAreNotSaved() {
        #expect(save(editor: 400, transitioning: true) == nil)
        #expect(save(editor: 0, bothVisible: false) == nil)
        #expect(save(editor: 400, width: 0) == nil)
    }

    @Test func extremeDragsAreClampedToTheRememberedRange() {
        // A 240 pt pane in a 2000 pt window is 12 %: remember 20 %, not a ratio that resets to 50 %.
        #expect(save(editor: 240, width: 2000) == 0.2)
        #expect(save(editor: 1760, width: 2000) == 0.8)
    }

    @Test func storedRatioIsAppliedWhenSensible() {
        #expect(SplitRatioPolicy.ratioToApply(stored: 0.4) == 0.4)
        #expect(SplitRatioPolicy.ratioToApply(stored: 0.2) == 0.2)
        #expect(SplitRatioPolicy.ratioToApply(stored: 0.8) == 0.8)
        #expect(SplitRatioPolicy.ratioToApply(stored: 0) == 0.5)      // never stored
        #expect(SplitRatioPolicy.ratioToApply(stored: 0.95) == 0.5)
        #expect(SplitRatioPolicy.ratioToApply(stored: -1) == 0.5)
    }

    @Test func ratioIsReappliedOnlyWhileANewWindowSettles() {
        #expect(SplitRatioPolicy.shouldReapplyAfterResize(splitWidthChanged: true, isSettling: true, isTransitioning: false))
        #expect(!SplitRatioPolicy.shouldReapplyAfterResize(splitWidthChanged: true, isSettling: false, isTransitioning: false))
        #expect(!SplitRatioPolicy.shouldReapplyAfterResize(splitWidthChanged: false, isSettling: true, isTransitioning: false))
        #expect(!SplitRatioPolicy.shouldReapplyAfterResize(splitWidthChanged: true, isSettling: true, isTransitioning: true))
    }
}
