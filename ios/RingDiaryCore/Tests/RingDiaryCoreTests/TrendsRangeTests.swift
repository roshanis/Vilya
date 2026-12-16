import XCTest
@testable import RingDiaryCore

final class TrendsRangeTests: XCTestCase {
    func testPickerOptionsAndClamping() {
        XCTAssertEqual(TrendsRange.options, [7, 30, 90, 365])
        XCTAssertEqual(TrendsRange.options.map(TrendsRange.pickerLabel(for:)), ["7d", "30d", "90d", "1y"])
        XCTAssertEqual(TrendsRange.clamp(7), 30)
        XCTAssertEqual(TrendsRange.clamp(30), 30)
        XCTAssertEqual(TrendsRange.clamp(90), 90)
        XCTAssertEqual(TrendsRange.clamp(365), 365)
        XCTAssertEqual(TrendsRange.clamp(500), 365)
    }

    func testLoadKeyTriggersAcrossRangeSyncMidnightReloadAndForeground() {
        let base = TrendsLoadKey(range: 90, version: 1, today: "2026-12-15", reloadToken: 1, active: true,
                                 isSyncing: false)
        XCTAssertTrue(base.shouldLoad)

        // 7d and 30d never trigger an extended store read.
        XCTAssertFalse(TrendsLoadKey(range: 7, version: 1, today: "2026-12-15", reloadToken: 1, active: true,
                                     isSyncing: false).shouldLoad)
        XCTAssertFalse(TrendsLoadKey(range: 30, version: 1, today: "2026-12-15", reloadToken: 1, active: true,
                                     isSyncing: false).shouldLoad)

        // Backgrounded or syncing defers the read, and flipping back changes the Equatable key so .task(id:) fires.
        let syncing = TrendsLoadKey(range: 90, version: 1, today: "2026-12-15", reloadToken: 1, active: true,
                                    isSyncing: true)
        XCTAssertFalse(syncing.shouldLoad)
        XCTAssertNotEqual(base, syncing)

        let background = TrendsLoadKey(range: 90, version: 1, today: "2026-12-15", reloadToken: 1, active: false,
                                       isSyncing: false)
        XCTAssertFalse(background.shouldLoad)
        XCTAssertNotEqual(base, background)

        // New phoneDataVersion, midnight rollover, or reloadToken each changes the key.
        XCTAssertNotEqual(base, TrendsLoadKey(range: 90, version: 2, today: "2026-12-15", reloadToken: 1, active: true,
                                              isSyncing: false))
        XCTAssertNotEqual(base, TrendsLoadKey(range: 90, version: 1, today: "2026-12-16", reloadToken: 1, active: true,
                                              isSyncing: false))
        XCTAssertNotEqual(base, TrendsLoadKey(range: 90, version: 1, today: "2026-12-15", reloadToken: 2, active: true,
                                              isSyncing: false))
    }

    func testSubtitlesAndShownDaysNeverLabelThirtyDaysAsNinetyOrYear() {
        var store = TrendsRangeStore<Int>()
        let defaultThirty = Array(1...30)

        // 7d and 30d slice the 30-day index immediately.
        XCTAssertEqual(store.state(for: 7, isSyncing: false), .ready)
        XCTAssertEqual(store.shownDays(for: 7, defaultTrends: defaultThirty), Array(24...30))
        XCTAssertEqual(TrendsRange.subtitle(range: 7, state: .ready), "The last 7 days with data")
        XCTAssertEqual(store.state(for: 30, isSyncing: false), .ready)
        XCTAssertEqual(store.shownDays(for: 30, defaultTrends: defaultThirty), defaultThirty)
        XCTAssertEqual(TrendsRange.subtitle(range: 30, state: .ready, fromMacSource: true),
                       "From this phone · The last 30 days with data")

        // Before 90d or 1y finishes loading, shownDays is nil (never 30d) and subtitle says Loading, never ready.
        for range in [90, 365] {
            let stateBeforeLoad = store.state(for: range, isSyncing: false)
            XCTAssertEqual(stateBeforeLoad, .loading)
            XCTAssertNil(store.shownDays(for: range, defaultTrends: defaultThirty))
            let sub = TrendsRange.subtitle(range: range, state: stateBeforeLoad)
            XCTAssertNotEqual(sub, "The last 90 days with data")
            XCTAssertNotEqual(sub, "The last year with data")
            XCTAssertTrue(sub.hasPrefix("Loading the last "))
        }

        // Once 365d finishes loading, subtitle switches to "The last year with data" and shownDays returns all 365.
        let ticket = try! XCTUnwrap(store.beginLoad(count: 365, version: 1, today: "2026-12-15"))
        XCTAssertTrue(store.finishLoad(count: 365, ticket: ticket, version: 1, days: Array(1...365)))
        XCTAssertEqual(store.state(for: 365, isSyncing: false), .ready)
        XCTAssertEqual(store.shownDays(for: 365, defaultTrends: defaultThirty)?.count, 365)
        XCTAssertEqual(TrendsRange.subtitle(range: 365, state: .ready), "The last year with data")
    }

    func testStaleTaskCannotOverwriteReloadAndReloadOrderRaceStillReloads() {
        var store = TrendsRangeStore<String>()

        // Start a 90d load, then beginReload() synchronously before the old task finishes.
        let staleTicket = try! XCTUnwrap(store.beginLoad(count: 90, version: 1, today: "2026-12-15"))
        let tokenBefore = store.reloadToken
        store.beginReload()
        XCTAssertGreaterThan(store.reloadToken, tokenBefore)
        XCTAssertNil(store.loadingRange)
        XCTAssertTrue(store.entries.isEmpty)

        // Stale task completion is rejected.
        XCTAssertFalse(store.finishLoad(count: 90, ticket: staleTicket, version: 1, days: ["stale"]))
        XCTAssertTrue(store.entries.isEmpty)

        // Race ordering: phoneDataVersion increments to 2 and TrendsScreen's .task runs beginLoad BEFORE
        // MainTabs calls DashboardModel.reload (beginReload).
        let earlyTicket = try! XCTUnwrap(store.beginLoad(count: 90, version: 2, today: "2026-12-15"))
        store.beginReload()
        // beginReload bumped reloadToken (so TrendsLoadKey changes and re-triggers) and cleared loadingRange.
        XCTAssertFalse(store.finishLoad(count: 90, ticket: earlyTicket, version: 2, days: ["early"]))
        let freshTicket = try! XCTUnwrap(store.beginLoad(count: 90, version: 2, today: "2026-12-15"))
        XCTAssertTrue(store.finishLoad(count: 90, ticket: freshTicket, version: 2, days: ["fresh-90"]))
        XCTAssertEqual(store.entries[90], ["fresh-90"])
        XCTAssertEqual(store.state(for: 90, isSyncing: false), .ready)
    }

    func testBusyDuringSyncRetriesCleanlyAndFailureSupportsRetry() {
        var store = TrendsRangeStore<Int>()

        // StoreError.busy marks waitingForSync and clears loadingRange so post-sync retry can start.
        let busyTicket = try! XCTUnwrap(store.beginLoad(count: 90, version: 1, today: "2026-12-15"))
        XCTAssertTrue(store.markBusy(count: 90, ticket: busyTicket, version: 1))
        XCTAssertEqual(store.state(for: 90, isSyncing: false), .waitingForSync)
        XCTAssertEqual(TrendsRange.subtitle(range: 90, state: store.state(for: 90, isSyncing: false)),
                       "Your ring is syncing…")
        XCTAssertNil(store.shownDays(for: 90, defaultTrends: Array(1...30)))

        // Sync finishes (isSyncing -> false): beginLoad starts immediately and succeeds.
        let retryTicket = try! XCTUnwrap(store.beginLoad(count: 90, version: 1, today: "2026-12-15"))
        XCTAssertTrue(store.finishLoad(count: 90, ticket: retryTicket, version: 1, days: Array(1...90)))
        XCTAssertEqual(store.state(for: 90, isSyncing: false), .ready)

        // Non-busy failure on 365d records .failed until retried with force: true.
        let failTicket = try! XCTUnwrap(store.beginLoad(count: 365, version: 1, today: "2026-12-15"))
        XCTAssertTrue(store.markFailed(count: 365, ticket: failTicket, version: 1))
        XCTAssertEqual(store.state(for: 365, isSyncing: false), .failed)
        XCTAssertEqual(TrendsRange.subtitle(range: 365, state: .failed), "Couldn't read the last year")
        XCTAssertNil(store.shownDays(for: 365, defaultTrends: Array(1...30)))

        let manualRetry = try! XCTUnwrap(store.beginLoad(count: 365, version: 1, today: "2026-12-15", force: true))
        XCTAssertEqual(store.state(for: 365, isSyncing: false), .loading)
        XCTAssertTrue(store.finishLoad(count: 365, ticket: manualRetry, version: 1, days: Array(1...120)))
        XCTAssertEqual(store.state(for: 365, isSyncing: false), .ready)
        XCTAssertEqual(store.shownDays(for: 365, defaultTrends: Array(1...30))?.count, 120)
    }

    func testCancellationAndMidnightRolloverAndDuplicateShortLabels() {
        var store = TrendsRangeStore<Int>()
        let t1 = try! XCTUnwrap(store.beginLoad(count: 90, version: 1, today: "2026-12-15"))
        store.cancelLoad(ticket: t1)
        XCTAssertNil(store.loadingRange)

        // After cancellation, a subsequent beginLoad is not blocked by a stale loadingRange.
        let t2 = try! XCTUnwrap(store.beginLoad(count: 90, version: 1, today: "2026-12-15"))
        XCTAssertTrue(store.finishLoad(count: 90, ticket: t2, version: 1, days: Array(1...90)))
        XCTAssertEqual(store.entries[90]?.count, 90)

        // Midnight rollover invalidates cached windows and advances reloadToken.
        let token = store.reloadToken
        store.updateToday("2026-12-16")
        XCTAssertGreaterThan(store.reloadToken, token)
        XCTAssertTrue(store.entries.isEmpty)

        // Duplicate short labels across two years are disambiguated with the 4-digit year.
        let labels = ["10 Dec", "11 Dec", "10 Dec"]
        let dupes = TrendsRange.duplicateShortLabels(labels)
        XCTAssertEqual(dupes, ["10 Dec"])
        XCTAssertEqual(TrendsRange.displayLabel(iso: "2025-12-10", shortLabel: "10 Dec", duplicateShortLabels: dupes),
                       "10 Dec 2025")
        XCTAssertEqual(TrendsRange.displayLabel(iso: "2026-12-10", shortLabel: "10 Dec", duplicateShortLabels: dupes),
                       "10 Dec 2026")
        XCTAssertEqual(TrendsRange.displayLabel(iso: "2026-12-11", shortLabel: "11 Dec", duplicateShortLabels: dupes),
                       "11 Dec")
    }
}
