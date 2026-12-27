/// Generates sort keys that order lexicographically, so a node can be placed
/// between two siblings by writing only its own key.
///
/// Keys are base-62 fractions and never end in the zero digit.
public enum FractionalIndex {
    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

    /// Returns a key that sorts after `lower` and before `upper`.
    /// `nil` means no bound on that side.
    public static func key(between lower: String?, and upper: String?) -> String {
        let a = Array((lower ?? "").utf8)
        let b = upper.map { Array($0.utf8) }
        return String(decoding: midpoint(a[...], b.map { $0[...] }), as: UTF8.self)
    }

    /// Returns `count` keys in order between `lower` and `upper`. They are
    /// spread out, so they stay short however many there are.
    static func keys(_ count: Int, between lower: String?, and upper: String?) -> [String] {
        guard count > 0 else { return [] }
        let middle = key(between: lower, and: upper)
        let before = count / 2
        return keys(before, between: lower, and: middle) + [middle]
            + keys(count - before - 1, between: middle, and: upper)
    }

    private static func midpoint(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>?) -> [UInt8] {
        if let b {
            // Strip the common prefix, reading `a` as padded with zero digits.
            var n = 0
            while n < b.count, (n < a.count ? a[a.startIndex + n] : digits[0]) == b[b.startIndex + n] {
                n += 1
            }
            if n > 0 {
                return Array(b.prefix(n)) + midpoint(a.dropFirst(n), b.dropFirst(n))
            }
        }

        let digitA = a.first.map(value(of:)) ?? 0
        let digitB = b?.first.map(value(of:)) ?? digits.count
        if digitB - digitA > 1 {
            return [digits[(digitA + digitB + 1) / 2]]
        }
        // The first digits are consecutive.
        if let b, b.count > 1 {
            return [b[b.startIndex]]
        }
        return [digits[digitA]] + midpoint(a.dropFirst(), nil)
    }

    private static func value(of digit: UInt8) -> Int {
        digits.firstIndex(of: digit) ?? 0
    }
}
