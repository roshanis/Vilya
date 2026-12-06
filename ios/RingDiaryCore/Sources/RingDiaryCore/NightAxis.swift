import Foundation

/// The night charts' time axis (the sleep stages and the overnight heart rate on the Last night card):
/// which hours get a dashed line and which of those also get a clock label ("02:00"). Plain dates and
/// numbers, so it is tested here; the app's `nightClockAxis` draws what it returns.
///
/// A clock label starts a few points to the right of its line and runs to the right (a screenshot of the
/// app shows "00:00" starting 5 points after the 00:00 line). So the app asks for room between a label's
/// line and the right end of the plot, and none at the left end.
public enum NightAxis {
    /// The width of a clock label ("00:00") at the default text size, in points. A screenshot of the app
    /// at 3x measured 88 to 89 pixels (29.3 to 29.7 points); rounded up to 30.
    public static let labelWidth: Double = 30

    /// The room the app asks for between a line and its label, in points, on top of the label's width:
    /// the 5 points a screenshot of the app shows between a line and the start of its label (14 to 15
    /// pixels at 3x), plus 3 to spare.
    public static let labelGap: Double = 8

    /// What the app takes off a chart's width to get its plot's width, in points: the 40-point label
    /// column on the right (`axisLabelColumn` in the app) plus 6 for the space between the plot and that
    /// column (a screenshot of the app at 3x measured 4.4 points).
    public static let plotInset: Double = 46

    /// The whole hours on `calendar`'s clock inside `domain` (both ends included) whose hour is a
    /// multiple of `hours`, in time order. Empty when `hours` is not positive or the domain has no length.
    ///
    /// It walks from the start of the first hour in steps of 15 minutes and keeps the instants that the
    /// calendar reads as a whole hour, so an hour after a clock change of 30 minutes is still found.
    public static func lines(every hours: Int, domain: ClosedRange<Date>, calendar: Calendar) -> [Date] {
        guard hours > 0, domain.upperBound > domain.lowerBound,
              let first = calendar.dateInterval(of: .hour, for: domain.lowerBound)?.start else { return [] }
        var out: [Date] = []
        var t = first
        while t <= domain.upperBound {
            if t >= domain.lowerBound {
                let c = calendar.dateComponents([.hour, .minute, .second], from: t)
                if c.minute == 0, c.second == 0, let hour = c.hour, hour % hours == 0 {
                    out.append(t)
                }
            }
            t = t.addingTimeInterval(15 * 60)
        }
        return out
    }

    /// The lines of `lines(every:domain:calendar:)` that have at least `labelRoom` of the domain's
    /// length between them and the end of the domain: the ones whose label the app expects to fit. No
    /// room is asked at the start.
    ///
    /// `labelRoom` is a share of the domain, 0 to 1 (from `labelRoom(labelWidth:gap:plotWidth:)`).
    /// Above 1 no line has that much room, so none is labelled. A negative value or one that is not a
    /// number says nothing about the room, so no line is labelled either.
    public static func labels(every hours: Int, domain: ClosedRange<Date>, calendar: Calendar,
                              labelRoom: Double) -> [Date] {
        guard labelRoom >= 0, labelRoom <= 1 else { return [] }   // also false for NaN
        let room = labelRoom * domain.upperBound.timeIntervalSince(domain.lowerBound)
        return lines(every: hours, domain: domain, calendar: calendar).filter {
            domain.upperBound.timeIntervalSince($0) >= room
        }
    }

    /// The share of the plot the app asks a label to have between its line and the plot's right end:
    /// (labelWidth + gap) / plotWidth. When the plot's width is not positive, or any input is negative
    /// or not a finite number, the room is unknown and this returns infinity, and `labels` then keeps
    /// no label.
    public static func labelRoom(labelWidth: Double, gap: Double, plotWidth: Double) -> Double {
        guard labelWidth.isFinite, gap.isFinite, plotWidth.isFinite,
              labelWidth >= 0, gap >= 0, plotWidth > 0 else { return .infinity }
        return (labelWidth + gap) / plotWidth
    }
}
