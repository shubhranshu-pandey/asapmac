import Foundation

/// Music owns a pair until both fingers lift. A lingering finger cannot start a new stroke.
struct MusicSwipe {
    private var start: [CGPoint] = []
    private var began = 0.0
    private var cancelled = false
    private var tap = false
    private(set) var direction = 0
    var claimed: Bool { !start.isEmpty }

    enum Event: Equatable { case toggle, step(Int), end }
    mutating func feed(_ points: [CGPoint], time: Double) -> Event? {
        if !claimed {
            guard points.count == 2 else { return nil }
            start = points
            began = time
            tap = true
            return nil
        }
        if points.isEmpty {
            defer { self = MusicSwipe() }
            return tap && time - began <= 0.3 ? .toggle : .end
        }
        guard !cancelled else { return nil }
        guard points.count == 2 else {
            cancelled = true
            if points.count > 2 { tap = false }
            direction = 0
            return .end
        }
        let delta = zip(points, start).map { p, q in CGPoint(x: p.x - q.x, y: p.y - q.y) }
        if delta.contains(where: { hypot($0.x, $0.y) > 0.035 }) { tap = false }
        guard direction == 0 else { return nil }
        let dx = (delta[0].x + delta[1].x) / 2
        guard abs(dx) > 0.08, delta.allSatisfy({ $0.x * dx > 0 && abs($0.x) > abs($0.y) }) else { return nil }
        direction = dx > 0 ? 1 : -1
        return .step(direction)
    }
}
