import CoreGraphics

/// The smallest box holding every rectangle added to it, the same to the bit in any order
/// (OPN-328).
///
/// A chain of `CGRect.union` re-derives each far edge from origin + size at every step, so
/// it rounds differently depending on the order it is fed; over a dictionary's values,
/// whose order Swift varies from one launch to the next, an edge that isn't a round binary
/// value (fishbone cause spacing divides by count + 1) landed a hair either side of an
/// integer and an exported image came out one pixel wider or narrower. This keeps the
/// minimum and maximum of every edge, which are exact, and subtracts once at the end.
public struct BoundingBox: Sendable, Equatable {
    private var minX = CGFloat.infinity
    private var minY = CGFloat.infinity
    private var maxX = -CGFloat.infinity
    private var maxY = -CGFloat.infinity

    public init() {}

    /// Takes in `rect`. A null rectangle is skipped, as `union` skips it; an empty one
    /// counts.
    public mutating func add(_ rect: CGRect) {
        guard !rect.isNull else { return }
        minX = min(minX, rect.minX)
        minY = min(minY, rect.minY)
        maxX = max(maxX, rect.maxX)
        maxY = max(maxY, rect.maxY)
    }

    /// The box so far; `.null` until a rectangle has been added.
    public var rect: CGRect {
        guard minX <= maxX, minY <= maxY else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

extension CGRect {
    /// The smallest rectangle holding all of `rects` (null ones skipped), the same in any
    /// order; `.null` for none. Use it in place of `reduce(.null) { $0.union($1) }` over
    /// anything unordered (`BoundingBox`, OPN-328).
    public static func enclosing(_ rects: some Sequence<CGRect>) -> CGRect {
        var box = BoundingBox()
        for r in rects { box.add(r) }
        return box.rect
    }
}
