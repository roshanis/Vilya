// RingScores: the few pieces of Python arithmetic the Mac's scores depend on, so the phone gets the
// same numbers bit for bit: sum() (compensated for floats since Python 3.12), round() (ties to even,
// and to a number of decimals), statistics.median, floor division and modulo, and "{:,}" digits.
import Foundation

/// A Python number: an int or a float. Sums that mix the two behave differently from all-float
/// sums in Python, so the scores keep track of which is which.
enum PyNum: Equatable {
    case int(Int)
    case float(Double)

    var double: Double {
        switch self {
        case .int(let v): return Double(v)
        case .float(let v): return v
        }
    }

    /// `self * w` for an int weight, as Python multiplies.
    func times(_ w: Int) -> PyNum {
        switch self {
        case .int(let v):
            let (p, overflow) = v.multipliedReportingOverflow(by: w)
            return overflow ? .float(Double(v) * Double(w)) : .int(p)
        case .float(let v): return .float(v * Double(w))
        }
    }
}

enum Py {
    /// Python 3.12's built-in `sum(items)` (start 0): exact integer addition while the items are
    /// ints, then Neumaier-compensated addition for floats; ints met after the first float are
    /// added plainly. The compensation is added at the end when it is non-zero and finite.
    static func sum(_ items: [PyNum]) -> PyNum {
        var i = 0
        var index = 0
        while index < items.count, case .int(let v) = items[index] {
            let (s, overflow) = i.addingReportingOverflow(v)
            if overflow { break }
            i = s
            index += 1
        }
        if index == items.count { return .int(i) }
        var f = Double(i) + items[index].double
        var c = 0.0
        index += 1
        while index < items.count {
            switch items[index] {
            case .float(let x):
                let t = f + x
                if abs(f) >= abs(x) {
                    c += (f - t) + x
                } else {
                    c += (x - t) + f
                }
                f = t
            case .int(let v):
                f += Double(v)
            }
            index += 1
        }
        if c != 0, c.isFinite { f += c }
        return .float(f)
    }

    /// `sum(xs)` for floats.
    static func sum(_ xs: [Double]) -> Double { sum(xs.map { PyNum.float($0) }).double }

    /// `sum(xs)` for ints (exact; a sum too large for Int falls back to floats).
    static func sum(_ xs: [Int]) -> PyNum { sum(xs.map { PyNum.int($0) }) }

    /// `sum(xs) / len(xs)` for floats, or nil for no values.
    static func mean(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : sum(xs) / Double(xs.count) }

    /// `round(x)` for a float: the nearest integer, ties to even. Nil when it is not finite or too
    /// large for Int (where Python raises).
    static func roundToInt(_ x: Double) -> Int? { toInt(x.rounded(.toNearestOrEven)) }

    /// `round(x, digits)` for a float: correctly rounded to `digits` decimals, ties to even.
    /// The C library's "%.Nf" gives exactly the decimal string Python's own rounding produces.
    static func round(_ x: Double, _ digits: Int) -> Double {
        guard x.isFinite, digits >= 0, digits <= 17 else { return x }
        let text = String(format: "%.\(digits)f", x)
        return Double(text) ?? x
    }

    /// `int(x)` for a float: toward zero. Nil when it is not finite or too large for Int.
    static func toInt(_ x: Double) -> Int? {
        guard x.isFinite, x > -9.2e18, x < 9.2e18 else { return nil }
        return Int(x)
    }

    /// `statistics.median` of ints: the middle value, or the mean of the two middle values.
    static func median(_ xs: [Int]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let n = s.count
        if n % 2 == 1 { return Double(s[n / 2]) }
        return Double(s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// `statistics.median` of floats.
    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let n = s.count
        if n % 2 == 1 { return s[n / 2] }
        return (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// `a // b` for ints (toward negative infinity).
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    /// `a % b` for ints (the sign of b).
    static func floorMod(_ a: Int, _ b: Int) -> Int { a - floorDiv(a, b) * b }

    /// `a % b` for floats (the sign of b).
    static func mod(_ a: Double, _ b: Double) -> Double {
        var m = a.truncatingRemainder(dividingBy: b)
        if m != 0 {
            if (b < 0) != (m < 0) { m += b }
        } else {
            m = b < 0 ? -0.0 : 0.0
        }
        return m
    }

    /// `f"{n:,}"`: digits grouped in threes with commas.
    static func grouped(_ n: Int) -> String {
        let digits = String(n.magnitude)
        var out = ""
        for (k, ch) in digits.enumerated() {
            if k > 0, (digits.count - k) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }

    /// `f"{n:02d}"` for 0 ≤ n.
    static func pad2(_ n: Int) -> String { n >= 0 && n < 10 ? "0\(n)" : "\(n)" }

    /// Stable sort, as Python's `sorted(key=...)`.
    static func stableSorted<T, K: Comparable>(_ xs: [T], by key: (T) -> K) -> [T] {
        xs.enumerated().sorted { a, b in
            let ka = key(a.element), kb = key(b.element)
            return ka < kb || (!(kb < ka) && a.offset < b.offset)
        }.map(\.element)
    }
}
