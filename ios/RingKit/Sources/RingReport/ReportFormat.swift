// RingReport: how the report writes numbers, dates and times. Fixed formats, the same on every phone
// (no locale), so the files read the same wherever they are opened.
import RingTime

public enum ReportFormat {
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "21 Nov 2026".
    public static func date(_ day: RingDay) -> String {
        "\(day.day) \(months[day.month - 1]) \(day.year)"
    }

    /// "21 Nov".
    public static func shortDate(_ day: RingDay) -> String {
        "\(day.day) \(months[day.month - 1])"
    }

    /// "23:05" (24-hour, as everywhere in the app).
    public static func clock(minuteOfDay: Int) -> String {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        return pad2(m / 60) + ":" + pad2(m % 60)
    }

    /// "7 h 32 min", "45 min", "8 h".
    public static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// "8,412".
    public static func grouped(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }

    /// `x` rounded half away from zero to `decimals` places, written with exactly that many decimals.
    public static func number(_ x: Double, decimals: Int) -> String {
        guard x.isFinite else { return "" }
        var scale = 1.0
        for _ in 0..<decimals { scale *= 10 }
        let scaled = (abs(x) * scale).rounded(.toNearestOrAwayFromZero)
        let whole = Int(scaled / scale)
        let negative = x < 0 && scaled > 0
        if decimals == 0 { return (negative ? "-" : "") + String(whole) }
        let frac = Int(scaled - Double(whole) * scale)
        var fracText = String(frac)
        while fracText.count < decimals { fracText = "0" + fracText }
        return (negative ? "-" : "") + String(whole) + "." + fracText
    }

    /// Degrees Celsius to Fahrenheit.
    public static func fahrenheit(_ celsius: Double) -> Double { celsius * 9 / 5 + 32 }

    /// One value of a measure as the report writes it: "7 h 32 min", "58 bpm", "33.8 °C (92.8 °F)",
    /// "8,412 steps".
    public static func value(_ x: Double, _ metric: ReportMetric) -> String {
        switch metric {
        case .sleep:
            return duration(minutes: Int(x.rounded(.toNearestOrAwayFromZero)))
        case .steps:
            return grouped(Int(x.rounded(.toNearestOrAwayFromZero)))
        case .skinTemp:
            return number(x, decimals: 1) + " \u{00B0}C (" + number(fahrenheit(x), decimals: 1) + " \u{00B0}F)"
        case .spo2:
            return number(x, decimals: 0) + "%"
        default:
            return number(x, decimals: metric.decimals) + " " + metric.unit
        }
    }

    static func pad2(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
}
