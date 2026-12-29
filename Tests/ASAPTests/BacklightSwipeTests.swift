import XCTest
@testable import ASAP

final class BacklightSwipeTests: XCTestCase {
    func testHorizontalSweepAndReversal() throws {
        var swipe = BacklightSwipe()
        swipe.begin(at: CGPoint(x: 0.2, y: 0.05))
        XCTAssertNil(swipe.update(CGPoint(x: 0.21, y: 0.055)))
        XCTAssertFalse(swipe.claimed)
        XCTAssertEqual(try XCTUnwrap(swipe.update(CGPoint(x: 0.5, y: 0.06))), 0.5, accuracy: 0.001)
        XCTAssertTrue(swipe.claimed)
        XCTAssertEqual(swipe.update(CGPoint(x: 0.98, y: 0.08)), 1)
        XCTAssertEqual(swipe.update(CGPoint(x: 0.02, y: 0.08)), 0)
        swipe.begin(at: CGPoint(x: 0.8, y: 0.05))
        XCTAssertEqual(swipe.update(CGPoint(x: 0.17, y: 0.05)), 0)
    }

    func testSlidersDrawingAndTapsStayOutsideTheGesture() {
        var swipe = BacklightSwipe()
        for p in [CGPoint(x: 0.05, y: 0.04), CGPoint(x: 0.95, y: 0.04), CGPoint(x: 0.35, y: 0.2)] {
            swipe.begin(at: p)
            XCTAssertFalse(swipe.pending)
            XCTAssertNil(swipe.update(CGPoint(x: 0.7, y: 0.05)))
        }
        swipe.begin(at: CGPoint(x: 0.45, y: 0.05))
        XCTAssertNil(swipe.update(CGPoint(x: 0.45, y: 0.05)))
        XCTAssertNil(swipe.update(CGPoint(x: 0.46, y: 0.15)))
        XCTAssertNil(swipe.update(CGPoint(x: 0.8, y: 0.05)))
        XCTAssertFalse(swipe.claimed)
    }
}
