import AppKit
import ObjectiveC

/// The bottom strip is part of the drawing pad until a horizontal drag wins.
struct BacklightSwipe {
    private var origin: CGPoint?
    private(set) var claimed = false
    var pending: Bool { origin != nil && !claimed }

    mutating func begin(at p: CGPoint) {
        self = BacklightSwipe()
        if p.y >= 0 && p.y <= 0.10 && p.x > Layout.edge && p.x < 1 - Layout.edge {
            origin = p
        }
    }

    mutating func update(_ p: CGPoint) -> Double? {
        guard let start = origin else { return nil }
        if !claimed {
            let dx = abs(p.x - start.x), dy = abs(p.y - start.y)
            guard p.y <= 0.12, dy < 0.04 else { origin = nil; return nil }
            guard dx >= 0.035 else { return nil }
            guard dx > dy * 1.5 else { origin = nil; return nil }
            claimed = true
        }
        // Keep the endpoints reachable without having to land on a side slider.
        let inset = Layout.edge + 0.015
        return min(1, max(0, (Double(p.x) - inset) / (1 - 2 * inset)))
    }
}

/// Resolve CoreBrightness only on demand. No backlit keyboard means no gesture.
final class KeyboardBacklight {
    private typealias Setter = @convention(c) (AnyObject, Selector, Float, UInt64) -> Void
    private let client: NSObject
    private let setter: Setter
    private static let write = NSSelectorFromString("setBrightness:forKeyboard:")
    private let keyboard: UInt64
    private var last: Float?

    init?() {
        let create = NSSelectorFromString("new")
        let list = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard Bundle(path: "/System/Library/PrivateFrameworks/CoreBrightness.framework")?.load() == true,
              let cls = NSClassFromString("KeyboardBrightnessClient"),
              let factory = class_getClassMethod(cls, create),
              let method = class_getInstanceMethod(cls, Self.write),
              method_getNumberOfArguments(method) == 4 else { return nil }
        typealias New = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let make = unsafeBitCast(method_getImplementation(factory), to: New.self)
        guard let object = make(cls as AnyObject, create)?.takeRetainedValue() as? NSObject,
              object.responds(to: list),
              let ids = object.perform(list)?.takeRetainedValue() as? [NSNumber],
              let first = ids.first else { return nil }
        client = object
        keyboard = first.uint64Value
        setter = unsafeBitCast(method_getImplementation(method), to: Setter.self)
    }

    func set(_ value: Double, starting: Bool) {
        let level = Float(value)
        if !starting, let last, last == level || (level > 0 && level < 1 && abs(last - level) < 0.005) { return }
        setter(client, Self.write, level, keyboard)
        last = level
    }
}
