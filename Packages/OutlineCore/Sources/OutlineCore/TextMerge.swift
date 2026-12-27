/// Merges two edits of the same text that were made apart.
///
/// The text is compared word by word. Edits to different words are both kept;
/// edits that overlap or touch are left for the caller to settle.
enum TextMerge {
    /// Texts whose differing parts have more words and marks than this are
    /// compared as one block, which keeps the cost of a merge bounded.
    private static let detailLimit = 2_000

    /// A run of the base text and what one side put in its place.
    private struct Hunk: Equatable {
        var range: Range<Int>
        var replacement: ArraySlice<Substring>
    }

    /// The text with both edits in it, or `nil` if they collide.
    static func merge(base: String, local: String, server: String) -> String? {
        if local == server || local == base { return server }
        if server == base { return local }

        let base = tokens(base)
        let ours = hunks(from: base, to: tokens(local))
        let theirs = hunks(from: base, to: tokens(server))

        var result = ""
        var at = 0
        var i = 0
        var j = 0
        func apply(_ hunk: Hunk) {
            for token in base[at..<hunk.range.lowerBound] { result += token }
            for token in hunk.replacement { result += token }
            at = hunk.range.upperBound
        }
        while i < ours.count || j < theirs.count {
            if i < ours.count, j < theirs.count {
                let a = ours[i]
                let b = theirs[j]
                if a.range == b.range, a.replacement.elementsEqual(b.replacement) {
                    apply(a)
                    i += 1
                    j += 1
                    continue
                }
                if a.range.lowerBound <= b.range.upperBound, b.range.lowerBound <= a.range.upperBound {
                    return nil
                }
            }
            if j == theirs.count || (i < ours.count && ours[i].range.lowerBound < theirs[j].range.lowerBound) {
                apply(ours[i])
                i += 1
            } else {
                apply(theirs[j])
                j += 1
            }
        }
        for token in base[at...] { result += token }
        return result
    }

    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Words, and every other character on its own.
    private static func tokens(_ text: String) -> [Substring] {
        var result: [Substring] = []
        var start = text.startIndex
        while start < text.endIndex {
            var end = text.index(after: start)
            if isWord(text[start]) {
                while end < text.endIndex, isWord(text[end]) { end = text.index(after: end) }
            }
            result.append(text[start..<end])
            start = end
        }
        return result
    }

    private static func hunks(from base: [Substring], to side: [Substring]) -> [Hunk] {
        var prefix = 0
        while prefix < base.count, prefix < side.count, base[prefix] == side[prefix] { prefix += 1 }
        var baseEnd = base.count
        var sideEnd = side.count
        while baseEnd > prefix, sideEnd > prefix, base[baseEnd - 1] == side[sideEnd - 1] {
            baseEnd -= 1
            sideEnd -= 1
        }
        let whole = Hunk(range: prefix..<baseEnd, replacement: side[prefix..<sideEnd])
        guard prefix < baseEnd, prefix < sideEnd,
              baseEnd - prefix + sideEnd - prefix <= detailLimit else { return [whole] }

        let difference = side[prefix..<sideEnd].difference(from: base[prefix..<baseEnd])
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(prefix + offset)
            case .insert(let offset, _, _): inserted.insert(prefix + offset)
            }
        }

        var result: [Hunk] = []
        var i = prefix
        var j = prefix
        while i < baseEnd || j < sideEnd {
            let baseStart = i
            let sideStart = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i == baseStart, j == sideStart {
                i += 1
                j += 1
                continue
            }
            // Neighboring words changed by one side are one edit, so that two
            // rewrites of a phrase collide instead of being shuffled together.
            if let last = result.last,
               !base[last.range.upperBound..<baseStart].contains(where: { isWord($0.first!) }) {
                result[result.count - 1] = Hunk(
                    range: last.range.lowerBound..<i,
                    replacement: side[last.replacement.startIndex..<j]
                )
            } else {
                result.append(Hunk(range: baseStart..<i, replacement: side[sideStart..<j]))
            }
        }
        return result
    }
}
