/// Keeps a large stored value out of line, in a shared immutable box replaced on every write,
/// so the struct holding it stays small (OPN-339).
///
/// `Node` and `Canvas` were each over 1 KB inline, mostly `TopicStyle?` (480 bytes) and
/// `CanvasStyle` (472). In a debug build every temporary copy of them gets its own stack slot,
/// so the merge path (`DocumentMerge.init` → `CanvasMerge.run` → `mergeSettings`) took about
/// 520 KB of stack: past the 512 KB of a Swift concurrency thread, where Swift Testing runs
/// tests and where the app's `Task`s run. One more stored field anywhere on that path ended
/// the process with SIGBUS in the stack guard page. Boxed, each of these fields is one pointer.
///
/// Reads and equality behave as before; a write allocates a new box (copies never share a
/// mutation). Equal boxes compare by identity first.
@propertyWrapper
public struct OutOfLine<Value: Hashable & Sendable>: Hashable, Sendable {
    final class Box: Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private var box: Box

    public init(wrappedValue: Value) { box = Box(wrappedValue) }

    public var wrappedValue: Value {
        get { box.value }
        set { box = Box(newValue) }
    }

    public static func == (a: Self, b: Self) -> Bool { a.box === b.box || a.box.value == b.box.value }

    public func hash(into h: inout Hasher) { h.combine(box.value) }
}

/// `OutOfLine` for an optional field: nil takes no box, so a topic without a style, task or
/// image allocates nothing for it.
@propertyWrapper
public struct OutOfLineOptional<Wrapped: Hashable & Sendable>: Hashable, Sendable {
    private var box: OutOfLine<Wrapped>.Box?

    public init() {}

    public init(wrappedValue: Wrapped?) { box = wrappedValue.map(OutOfLine.Box.init) }

    public var wrappedValue: Wrapped? {
        get { box?.value }
        set { box = newValue.map(OutOfLine.Box.init) }
    }

    public static func == (a: Self, b: Self) -> Bool {
        switch (a.box, b.box) {
        case (nil, nil): return true
        case (let x?, let y?): return x === y || x.value == y.value
        default: return false
        }
    }

    public func hash(into h: inout Hasher) { h.combine(wrappedValue) }
}
