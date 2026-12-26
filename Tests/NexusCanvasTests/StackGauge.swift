import Darwin

/// How deep the main thread's stack has been. What is bound to the main actor can't run on a thread
/// with a small stack, so the stack below here is filled with a pattern, and how far down it was
/// written over since is what was used. It says what an iPad's main thread, which has 1 MB, would
/// need, without running out of the Mac's 8.
///
/// A function that takes room and doesn't write to all of it can hide some, and what is used within
/// `margin` of where the gauge is made counts as that much.
/// The iPad's hosted tests have a copy (App/iOS/Tests/DeepDocumentTests.swift).
@MainActor
struct StackGauge {
    private static let pattern: UInt64 = 0xA5C3_5A3C_A5C3_5A3C
    /// Left alone: what the gauge itself uses, and the guard page at the other end.
    private static let margin: UInt = 64 << 10

    /// The stack's size.
    let size: Int
    private let top: UInt
    private let low: UInt
    private let high: UInt

    init() {
        let me = pthread_self()
        size = pthread_get_stacksize_np(me)
        top = UInt(bitPattern: pthread_get_stackaddr_np(me))
        var local: UInt64 = 0
        let here = withUnsafeMutablePointer(to: &local) { UInt(bitPattern: $0) }
        low = (top - UInt(size) + Self.margin) & ~15
        high = (here - Self.margin) & ~15
        precondition(low < high && here < top, "not on the main thread, or no room left on it")
        var pattern = Self.pattern
        memset_pattern8(UnsafeMutableRawPointer(bitPattern: low)!, &pattern, Int(high - low))
    }

    /// The most bytes in use at once since the gauge was made, from the top of the stack.
    var used: Int {
        var at = low
        while at < high, UnsafePointer<UInt64>(bitPattern: at)!.pointee == Self.pattern { at += 8 }
        return Int(top - at)
    }

    /// The most bytes in use while `body` ran, from the top of the stack.
    static func used(by body: () throws -> Void) rethrows -> Int {
        let gauge = StackGauge()
        try body()
        return gauge.used
    }
}
