import XCTest

/// Touches of several fingers with a path each, which XCUITest offers only as a pinch or a rotation.
enum TwoFingers {
    struct Unavailable: Error {}

    /// Each path is the points of one finger with their times in seconds; the finger lifts after its last point.
    static func perform(_ paths: [[(CGPoint, Double)]], orientation: UIInterfaceOrientation = .portrait) throws {
        guard let recordClass = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type,
              let pathClass = NSClassFromString("XCPointerEventPath") as? NSObject.Type else { throw XCTSkip("XCTest has no event records") }
        typealias Alloc = @convention(c) (AnyObject, Selector) -> Unmanaged<NSObject>
        typealias InitRecord = @convention(c) (NSObject, Selector, NSString, Int) -> Unmanaged<NSObject>
        typealias InitPath = @convention(c) (NSObject, Selector, CGPoint, Double) -> Unmanaged<NSObject>
        typealias Move = @convention(c) (NSObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (NSObject, Selector, Double) -> Void
        typealias Synthesize = @convention(c) (NSObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool

        func imp<T>(_ object: AnyObject, _ name: String, _: T.Type) throws -> (T, Selector) {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(object_getClass(object), selector) else { throw XCTSkip("XCTest has no \(name)") }
            return (unsafeBitCast(method_getImplementation(method), to: T.self), selector)
        }
        func alloc(_ type: NSObject.Type) throws -> NSObject {
            let (make, selector) = try imp(type, "alloc", Alloc.self)
            return make(type, selector).takeUnretainedValue()
        }

        let empty = try alloc(recordClass)
        let (initRecord, recordSelector) = try imp(empty, "initWithName:interfaceOrientation:", InitRecord.self)
        let record = initRecord(empty, recordSelector, "fingers", orientation.rawValue).takeUnretainedValue()
        for points in paths {
            guard let start = points.first, let end = points.last else { continue }
            let blank = try alloc(pathClass)
            let (initPath, pathSelector) = try imp(blank, "initForTouchAtPoint:offset:", InitPath.self)
            let path = initPath(blank, pathSelector, start.0, start.1).takeUnretainedValue()
            let (move, moveSelector) = try imp(path, "moveToPoint:atOffset:", Move.self)
            for point in points.dropFirst() { move(path, moveSelector, point.0, point.1) }
            let (lift, liftSelector) = try imp(path, "liftUpAtOffset:", Lift.self)
            lift(path, liftSelector, end.1 + 0.02)
            record.perform(NSSelectorFromString("addPointerEventPath:"), with: path)
        }
        var error: NSError?
        let (synthesize, synthesizeSelector) = try imp(record, "synthesizeWithError:", Synthesize.self)
        if !synthesize(record, synthesizeSelector, &error) { throw error ?? Unavailable() }
    }
}
