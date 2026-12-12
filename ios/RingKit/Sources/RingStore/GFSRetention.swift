// RingStore: guarded Grandfather-Father-Son (GFS) retention policy for dated backups.
// Matches backup_retention.py (`gfs_keep_days`) identically:
//   - Daily:   keep the 7 most recent backup days (also the hard safety floor: minKeep = 7)
//   - Weekly:  keep the newest backup in each of the 5 most recent distinct ISO weeks
//              (guarantees at least 4 weekly checkpoints beyond the daily window)
//   - Monthly: keep the newest backup in each of the 12 most recent distinct calendar months
//   - Yearly:  keep the newest backup in every calendar year forever
//
// Pure function of calendar days: never depends on the current wall clock, so a clock jump cannot
// wipe historical backups.
import Foundation
import RingTime

public enum GFSRetention {
    public static let defaultDaily = 7
    public static let defaultWeekly = 4
    public static let defaultMonthly = 12
    public static let defaultMinKeep = 7

    private struct YearWeek: Hashable {
        let year: Int
        let week: Int
    }

    private struct YearMonth: Hashable {
        let year: Int
        let month: Int
    }

    private static var isoCalendar: Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func isoYearWeek(of day: RingDay) -> YearWeek {
        let comps = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        let cal = isoCalendar
        guard let date = cal.date(from: comps) else { return YearWeek(year: day.year, week: 1) }
        let parts = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return YearWeek(year: parts.yearForWeekOfYear ?? day.year, week: parts.weekOfYear ?? 1)
    }

    /// Returns the subset of `days` to keep under GFS retention.
    public static func keepDays(_ days: [RingDay], daily: Int = defaultDaily, weekly: Int = defaultWeekly,
                                monthly: Int = defaultMonthly, minKeep: Int = defaultMinKeep) -> Set<RingDay> {
        let unique = Set(days).sorted(by: >)
        let floor = max(daily, minKeep)
        if unique.count <= floor { return Set(unique) }

        var keep = Set(unique.prefix(floor))

        var seenWeeks = Set<YearWeek>()
        let maxWeeks = weekly + 1
        for day in unique {
            let wk = isoYearWeek(of: day)
            if seenWeeks.insert(wk).inserted, seenWeeks.count <= maxWeeks {
                keep.insert(day)
            }
        }

        var seenMonths = Set<YearMonth>()
        for day in unique {
            let ym = YearMonth(year: day.year, month: day.month)
            if seenMonths.insert(ym).inserted, seenMonths.count <= monthly {
                keep.insert(day)
            }
        }

        var seenYears = Set<Int>()
        for day in unique {
            if seenYears.insert(day.year).inserted {
                keep.insert(day)
            }
        }

        return keep
    }
}
