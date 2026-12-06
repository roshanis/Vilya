// RingHealthTests: shared helpers for the plan, ledger and export tests. A home clock at -21600 with one set
// long before the window, a window ending 2026-11-19, a few synthetic steps slots and two synthetic nights.
import RingHealth
import RingStore
import RingTime

enum E {
    static let zone = H.fixed(-21600)
    static let map = RingClockMap(sets: [H.set("2026-10-01T07:40:00", -21600)], zone: zone)
    static let today = H.day("2026-11-19")
    static let window = HealthMapping.window(today: today)
    /// 2026-11-19 12:00 at home.
    static let now = H.unix("2026-11-19T12:00", -21600)
    static let both: Set<HealthKind> = [.steps, .sleep]
    /// A range holding every day the tests use.
    static let everything = H.day("2000-01-01")...H.day("2100-01-01")

    static func point(_ wall: String, _ value: Double) -> SeriesPoint { SeriesPoint(ts: H.m(wall), value: value) }

    static let steps = [point("2026-11-17T08:00", 100), point("2026-11-17T08:15", 200), point("2026-11-18T09:00", 300)]

    /// Wake day 2026-11-18: in bed and four stages (light, deep, rem, awake).
    static let night18 = H.night("2026-11-17T23:00", "2026-11-18T06:00",
                                 [("light", 120), ("deep", 60), ("rem", 90), ("awake", 10)])
    /// The same night read again: its start 4 minutes later and one stage fewer.
    static let night18Reread = H.night("2026-11-17T23:04", "2026-11-18T06:00", [("light", 120), ("deep", 60), ("rem", 90)])
    /// Wake day 2026-11-19: in bed and two stages.
    static let night19 = H.night("2026-11-18T23:30", "2026-11-19T06:30", [("light", 200), ("deep", 100)])

    static let d17 = H.day("2026-11-17")
    static let d18 = H.day("2026-11-18")
    static let d19 = H.day("2026-11-19")

    static func rows(steps: [SeriesPoint] = steps, nights: [RingDay: SleepSession]? = nil) -> HealthSourceRows {
        HealthSourceRows(window: window, steps: steps, nights: nights ?? [d18: night18, d19: night19])
    }

    static var base: HealthSourceRows { rows() }

    static func wanted(_ rows: HealthSourceRows, kinds: Set<HealthKind> = both, now: Int64 = now) -> HealthWanted {
        HealthMapping.wanted(rows, kinds: kinds, map: map, now: now, zone: zone)
    }

    /// The plans applied to a ledger kept as plain rows.
    static func applied(_ plans: [HealthGroupPlan], to ledger: [HealthLedgerRow]) -> [HealthLedgerRow] {
        var byID: [String: HealthLedgerRow] = [:]
        for row in ledger { byID[row.syncID] = row }
        for plan in plans {
            for sample in plan.writes { byID[sample.syncID] = HealthLedgerRow(sample) }
            for id in plan.deletes { byID[id] = nil }
        }
        return byID.values.sorted { $0.syncID < $1.syncID }
    }

    /// Identifier, start, end and ledger value of each sample, sorted: what Health would show, without versions.
    static func content(_ samples: [HealthSample]) -> [String] {
        samples.map { "\($0.syncID)|\($0.start)|\($0.end)|\($0.ledgerValue)" }.sorted()
    }

    static func content(_ rows: [HealthLedgerRow]) -> [String] {
        rows.map { "\($0.syncID)|\($0.start)|\($0.end)|\($0.value)" }.sorted()
    }

    static func ids(_ plans: [HealthGroupPlan]) -> [String] { plans.flatMap { $0.writes.map(\.syncID) } }
}

/// A high-water mark in memory. It notes how many writer calls had been made each time it was stored.
final class MemoryHighWater: VersionHighWater, @unchecked Sendable {
    var value: Int64?
    private(set) var stores: [Int64] = []
    private(set) var callsAtStore: [Int] = []
    let writer: FakeHealthWriter?

    init(_ value: Int64? = nil, writer: FakeHealthWriter? = nil) {
        self.value = value
        self.writer = writer
    }

    func load() -> Int64? { value }

    func store(_ value: Int64) {
        self.value = value
        stores.append(value)
        callsAtStore.append(writer?.calls.count ?? 0)
    }
}
