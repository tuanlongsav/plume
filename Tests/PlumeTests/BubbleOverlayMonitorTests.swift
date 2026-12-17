import XCTest
@testable import PlumeBubble

final class BubbleOverlayMonitorTests: XCTestCase {

    func testDraggingAlwaysUsesHighFrequencyPoll() {
        XCTAssertEqual(
            BubblePollPolicy.mode(isDragging: true, screenCount: 1, followActiveDisplay: false),
            .dragging
        )
        XCTAssertEqual(
            BubblePollPolicy.mode(isDragging: true, screenCount: 3, followActiveDisplay: true),
            .dragging
        )
        XCTAssertLessThanOrEqual(BubblePollPolicy.Mode.dragging.interval, 1.0 / 29.0)
    }

    func testSingleDisplayIdleUsesLowPowerKeepAlive() {
        let mode = BubblePollPolicy.mode(isDragging: false, screenCount: 1, followActiveDisplay: true)
        XCTAssertEqual(mode, .idleKeepAlive)
        XCTAssertGreaterThanOrEqual(mode.interval, 2.0)
        XCTAssertGreaterThanOrEqual(mode.tolerance, 0.25)
    }

    func testMultiDisplayWithFollowOffUsesLowPowerKeepAlive() {
        let mode = BubblePollPolicy.mode(isDragging: false, screenCount: 2, followActiveDisplay: false)
        XCTAssertEqual(mode, .idleKeepAlive)
    }

    func testMultiDisplayWithFollowOnUsesCalmerWatchCadence() {
        let mode = BubblePollPolicy.mode(isDragging: false, screenCount: 2, followActiveDisplay: true)
        XCTAssertEqual(mode, .multiDisplayWatch)
        XCTAssertGreaterThanOrEqual(mode.interval, 0.15)
        XCTAssertLessThanOrEqual(mode.interval, 0.30)
        XCTAssertGreaterThanOrEqual(mode.foreignScreenThreshold, 2)
    }
}
