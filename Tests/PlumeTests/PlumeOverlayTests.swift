import AppKit
import XCTest
@testable import PlumeBubble
@testable import PlumeUI

final class PlumeOverlayTests: XCTestCase {

    /// Apple defines two separate mutually exclusive groups in `NSWindow.h`:
    /// - Fullscreen group: `.fullScreenPrimary`, `.fullScreenAuxiliary`, `.fullScreenNone`
    /// - Stage Manager / app group: `.primary`, `.auxiliary`, `.canJoinAllApplications`
    ///
    /// Both `.fullScreenAuxiliary` (eligibility for another app's fullscreen Space)
    /// and `.canJoinAllApplications` (joining other apps' sets/Spaces) must be set,
    /// without mixing mutually exclusive flags within either group.
    func testCollectionBehaviorSetsValidFullscreenAndCrossAppFlags() {
        let b = PlumeOverlay.collectionBehavior
        XCTAssertTrue(b.contains(.canJoinAllSpaces))
        XCTAssertTrue(b.contains(.fullScreenAuxiliary))
        XCTAssertTrue(b.contains(.fullScreenDisallowsTiling))
        XCTAssertTrue(b.contains(.canJoinAllApplications))
        XCTAssertTrue(b.contains(.stationary))
        XCTAssertTrue(b.contains(.ignoresCycle))

        // Mutually exclusive peers must never be mixed in.
        XCTAssertFalse(b.contains(.fullScreenPrimary))
        XCTAssertFalse(b.contains(.fullScreenNone))
        XCTAssertFalse(b.contains(.fullScreenAllowsTiling))
        XCTAssertFalse(b.contains(.primary))
        XCTAssertFalse(b.contains(.auxiliary))
        XCTAssertFalse(b.contains(.moveToActiveSpace))
        XCTAssertFalse(b.contains(.managed))
        XCTAssertFalse(b.contains(.transient))
        XCTAssertFalse(b.contains(.participatesInCycle))
    }

    func testModalLevelSitsAboveOverlayLevel() {
        XCTAssertGreaterThan(PlumeOverlay.modalLevel.rawValue, PlumeOverlay.level.rawValue)
    }

    func testToggleCollapseRequiresActiveSpaceAndVisibleAlpha() {
        XCTAssertTrue(BubbleCardVisibility.shouldToggleCollapse(
            toggle: true, isExpanded: true, isVisible: true,
            isOnActiveSpace: true, alphaValue: 1.0, isSameTarget: true
        ))
        // Stranded on another Space: clicking the bubble must re-show, not collapse.
        XCTAssertFalse(BubbleCardVisibility.shouldToggleCollapse(
            toggle: true, isExpanded: true, isVisible: true,
            isOnActiveSpace: false, alphaValue: 1.0, isSameTarget: true
        ))
        // Mid-fade / invisible alpha: do not misread as visible toggle-off.
        XCTAssertFalse(BubbleCardVisibility.shouldToggleCollapse(
            toggle: true, isExpanded: true, isVisible: true,
            isOnActiveSpace: true, alphaValue: 0.02, isSameTarget: true
        ))
        XCTAssertFalse(BubbleCardVisibility.shouldToggleCollapse(
            toggle: false, isExpanded: true, isVisible: true,
            isOnActiveSpace: true, alphaValue: 1.0, isSameTarget: true
        ))
    }

    func testNeedsSpaceReattachOnlyWhenVisibleOffActiveSpace() {
        XCTAssertTrue(BubbleCardVisibility.needsSpaceReattach(isVisible: true, isOnActiveSpace: false))
        XCTAssertFalse(BubbleCardVisibility.needsSpaceReattach(isVisible: true, isOnActiveSpace: true))
        XCTAssertFalse(BubbleCardVisibility.needsSpaceReattach(isVisible: false, isOnActiveSpace: false))
    }

    func testResignKeyGraceWindowFiltersImmediateFullscreenBounce() {
        XCTAssertTrue(BubbleCardVisibility.shouldIgnoreResignKey(
            openedAt: 10.0, now: 10.10, pointerInsideCardOrChain: false
        ))
        XCTAssertTrue(BubbleCardVisibility.shouldIgnoreResignKey(
            openedAt: 10.0, now: 10.30, pointerInsideCardOrChain: true
        ))
        XCTAssertFalse(BubbleCardVisibility.shouldIgnoreResignKey(
            openedAt: 10.0, now: 10.30, pointerInsideCardOrChain: false
        ))
        XCTAssertFalse(BubbleCardVisibility.shouldIgnoreResignKey(
            openedAt: 10.0, now: 10.50, pointerInsideCardOrChain: true
        ))
    }
}
