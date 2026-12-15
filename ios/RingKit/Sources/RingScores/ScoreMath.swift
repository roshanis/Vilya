// RingScores: small pure-Swift numeric and formatting helpers shared by scoring, battery stats,
// baselines, and morning-note facts.
import Foundation

enum ScoreMath {
    static func sum(_ xs: [Double]) -> Double { xs.reduce(0, +) }

    static func mean(_ xs: [Double]) -> Double? {
        xs.isEmpty ? nil : sum(xs) / Double(xs.count)
    }

    /// Nearest integer, ties to even; nil when not finite or outside Int range.
    static func roundToInt(_ x: Double) -> Int? {
        toInt(x.rounded(.toNearestOrEven))
    }

    /// Rounds `x` to `digits` decimal places (ties to even).
    static func round(_ x: Double, _ digits: Int) -> Double {
        guard x.isFinite, digits >= 0, digits <= 17 else { return x }
        let text = String(format: "%.\(digits)f", x)
        return Double(text) ?? x
    }

    /// Truncates toward zero; nil when not finite or outside Int range.
    static func toInt(_ x: Double) -> Int? {
        guard x.isFinite, x > -9.2e18, x < 9.2e18 else { return nil }
        return Int(x)
    }

    static func median(_ xs: [Int]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let n = s.count
        return n % 2 == 1 ? Double(s[n / 2]) : Double(s[n / 2 - 1] + s[n / 2]) / 2
    }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// Integer floor division (toward negative infinity).
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
    }

    /// Euclidean modulo with the sign of `b`.
    static func floorMod(_ a: Int, _ b: Int) -> Int { a - floorDiv(a, b) * b }

    /// Floating-point modulo with the sign of `b`.
    static func mod(_ a: Double, _ b: Double) -> Double {
        var m = a.truncatingRemainder(dividingBy: b)
        if m != 0 {
            if (b < 0) != (m < 0) { m += b }
        } else {
            m = b < 0 ? -0.0 : 0.0
        }
        return m
    }

    /// Formats an integer with ASCII comma thousands separators ("10,000").
    static func grouped(_ n: Int) -> String {
        let digits = String(n.magnitude)
        var out = ""
        for (k, ch) in digits.enumerated() {
            if k > 0, (digits.count - k) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }

    static func pad2(_ n: Int) -> String { n >= 0 && n < 10 ? "0\(n)" : "\(n)" }

    /// Stable sort preserving original order for equal keys.
    static func stableSorted<T, K: Comparable>(_ xs: [T], by key: (T) -> K) -> [T] {
        xs.enumerated().sorted { a, b in
            let ka = key(a.element), kb = key(b.element)
            return ka < kb || (!(kb < ka) && a.offset < b.offset)
        }.map(\.element)
    }
}
