import CoreGraphics
import Testing

/// Where the candidate bar lands, in the cases a live window makes awkward to
/// reach: the bottom of a display, the right edge, and a second monitor.
///
/// Screen coordinates are Cocoa's, origin bottom-left.
struct CandidatePlacementTests {
    /// A 1440x900 display with the menu bar taken out of the top.
    static let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
    /// A second display placed to the right, as System Settings would arrange it.
    static let right = CGRect(x: 1440, y: 0, width: 1920, height: 1055)

    static let barSize = CGSize(width: 260, height: 34)

    @Test func sitsBelowTheCaretLineAndAlignsWithIt() {
        let caret = CGRect(x: 400, y: 500, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [Self.main],
            gap: 4
        )
        #expect(frame.minX == 400)
        #expect(frame.maxY == 496)   // 4 pt under the bottom of the line
        #expect(frame.size == Self.barSize)
    }

    @Test func flipsAboveTheLineWhenBelowWouldRunOffTheBottom() {
        let caret = CGRect(x: 100, y: 10, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [Self.main],
            gap: 4
        )
        #expect(frame.minY == 32)    // caret top (28) + gap
        #expect(frame.minY >= Self.main.minY)
    }

    /// A caret in a display too short to hold the bar on either side must not end
    /// up under the menu bar or below the Dock.
    @Test func staysOnScreenWhenNeitherSideFits() {
        let cramped = CGRect(x: 0, y: 0, width: 800, height: 40)
        let caret = CGRect(x: 10, y: 12, width: 2, height: 16)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [cramped],
            gap: 4
        )
        #expect(frame.minY >= cramped.minY)
        #expect(frame.maxY <= cramped.maxY)
    }

    @Test func pullsBackFromTheRightEdgeInsteadOfHangingOff() {
        let caret = CGRect(x: 1380, y: 500, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [Self.main],
            gap: 4
        )
        #expect(frame.maxX == Self.main.maxX)
        #expect(frame.minX < 1380)
    }

    @Test func staysOnTheDisplayTheCaretIsOn() {
        let caret = CGRect(x: 2000, y: 900, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [Self.main, Self.right],
            gap: 4
        )
        #expect(Self.right.contains(CGPoint(x: frame.midX, y: frame.midY)))
        #expect(frame.minX == 2000)
    }

    /// A caret near the right edge of the left display must not spill onto the
    /// second monitor, even though the pixels next to it are live.
    @Test func doesNotSpillOntoTheNeighbouringDisplay() {
        let caret = CGRect(x: 1400, y: 500, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [Self.main, Self.right],
            gap: 4
        )
        #expect(frame.maxX <= Self.main.maxX)
    }

    /// A caret between displays, which happens with displays of unequal height.
    @Test func fallsBackToTheNearestDisplayForAnOffScreenCaret() {
        let low = CGRect(x: 1440, y: 200, width: 1920, height: 855)
        let caret = CGRect(x: 2000, y: 60, width: 2, height: 18)
        let host = CandidatePlacement.hostFrame(for: caret, in: [Self.main, low])
        #expect(host == low)
    }

    @Test func placesBelowTheCaretWhenNoDisplayIsReported() {
        let caret = CGRect(x: 300, y: 400, width: 2, height: 18)
        let frame = CandidatePlacement.frame(
            anchor: caret,
            size: Self.barSize,
            visibleFrames: [],
            gap: 4
        )
        #expect(frame.minX == 300)
        #expect(frame.maxY == 396)
    }
}

struct CandidateSelectionTests {
    @Test func stepsForwardAndWrapsAtTheEnd() {
        #expect(CandidateSelection.moved(from: 0, by: 1, count: 3) == 1)
        #expect(CandidateSelection.moved(from: 2, by: 1, count: 3) == 0)
    }

    @Test func stepsBackAndWrapsAtTheStart() {
        #expect(CandidateSelection.moved(from: 1, by: -1, count: 3) == 0)
        #expect(CandidateSelection.moved(from: 0, by: -1, count: 3) == 2)
    }

    @Test func holdsAtTheBaselineSlotWithNoCandidates() {
        #expect(CandidateSelection.moved(from: 0, by: 1, count: 0) == 0)
        #expect(CandidateSelection.moved(from: 0, by: -1, count: 0) == 0)
    }
}
