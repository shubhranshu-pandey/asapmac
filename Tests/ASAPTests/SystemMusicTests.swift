import XCTest
@testable import ASAP

final class SystemMusicTests: XCTestCase {
    func testSwipeAndRelease() {
        for d in [-1, 1] {
            var g = MusicSwipe()
            let a = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.5, y: 0.3)]
            let b = a.map { CGPoint(x: $0.x + CGFloat(d) * 0.1, y: $0.y) }
            XCTAssertNil(g.feed(a, time: 0))
            XCTAssertEqual(g.feed(b, time: 0.1), .step(d))
            XCTAssertNil(g.feed(b, time: 1))
            XCTAssertEqual(g.direction, d)
            XCTAssertEqual(g.feed([b[0]], time: 1.1), .end)
            XCTAssertEqual(g.direction, 0)
            XCTAssertEqual(g.feed([], time: 1.2), .end)
        }
    }

    func testTwoFingerTapOnly() {
        var g = MusicSwipe()
        let a = [CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.5, y: 0.3)]
        _ = g.feed(a, time: 0)
        _ = g.feed([a[0]], time: 0.1)
        XCTAssertEqual(g.feed([], time: 0.2), .toggle)
        _ = g.feed(a, time: 1)
        XCTAssertEqual(g.feed([], time: 2), .end)
        _ = g.feed(a, time: 3)
        XCTAssertNil(g.feed(a.map { CGPoint(x: $0.x, y: 0.5) }, time: 3.1))
        XCTAssertEqual(g.feed([], time: 3.2), .end)
    }

    func testPlayback() throws {
        func parse(_ json: String) throws -> PlaybackEvent.Item {
            try JSONDecoder().decode(PlaybackEvent.self, from: Data(json.utf8)).payload
        }
        let item = try parse(#"{"payload":{"title":"Song","artist":"Artist","playing":false,"artworkData":"YQ=="}}"#)
        XCTAssertEqual(item.track?.title, "Song")
        XCTAssertEqual(item.playing, false)
        XCTAssertEqual(item.artworkData, Data([97]))
        XCTAssertNil(try parse(#"{"payload":{}}"#).track)
        XCTAssertNil(try parse(#"{"payload":{"title":"Clip","mediaType":"Video"}}"#).track)
    }
}
