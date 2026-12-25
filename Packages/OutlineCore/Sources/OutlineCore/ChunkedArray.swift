/// An array kept in pieces of a fixed size.
///
/// A copy shares every piece, and changing one element of the copy copies
/// only the piece it is in. An outline kept for undo therefore costs one
/// piece per edit however long the outline is.
struct ChunkedArray<Element> {
    private static var shift: Int { 8 }
    private static var mask: Int { (1 << shift) - 1 }

    private var chunks: ContiguousArray<ContiguousArray<Element>> = []
    private(set) var count = 0

    var indices: Range<Int> { 0..<count }

    subscript(index: Int) -> Element {
        // Lending the element, not returning a copy, keeps a walk over the
        // whole array free of reference counting.
        _read { yield chunks[index >> Self.shift][index & Self.mask] }
        _modify { yield &chunks[index >> Self.shift][index & Self.mask] }
    }

    mutating func append(_ element: Element) {
        if count & Self.mask == 0 {
            var chunk = ContiguousArray<Element>()
            chunk.reserveCapacity(Self.mask + 1)
            chunks.append(chunk)
        }
        chunks[chunks.count - 1].append(element)
        count += 1
    }

    mutating func reserveCapacity(_ capacity: Int) {
        chunks.reserveCapacity((capacity + Self.mask) >> Self.shift)
    }
}

extension ChunkedArray: Sendable where Element: Sendable {}
