// What the home screen widget's faces and the app's hooks decide (WidgetFaceRules.swift). Synthetic data
// only, fixed instants, and calendars in Europe/London and America/Los_Angeles: never the system clock or
// the system time zone.
import Foundation
import XCTest
@testable import RingDiaryCore

private let london = TimeZone(identifier: "Europe/London")!
private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
private let en = Locale(identifier: "en_GB")

private func cal(_ tz: TimeZone) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

private func at(_ text: String, _ tz: TimeZone = london) -> Date {
    WallClock.date(text, timeZone: tz)!
}

private func row(_ date: String, _ readiness: Int?, _ sleep: Int?, calibrating: Bool = false, nights: Int? = nil,
                 night: Bool = true) -> WidgetSnapshot.Day {
    WidgetSnapshot.Day(date: date, readiness: readiness, sleep: sleep, calibrating: calibrating,
                       calibrationNights: nights, night: night)
}

private func snapshot(lastSync: Date?, lastFullSync: Date?, appExpires: Date? = nil,
                      days: [WidgetSnapshot.Day]) -> WidgetSnapshot {
    WidgetSnapshot(writtenAt: lastSync ?? at("2026-11-01T12:00"), ringChosen: true, wakeMinute: 450,
                   lastSync: lastSync, lastFullSync: lastFullSync, appExpires: appExpires, nightEnd: nil, days: days)
}

/// The kind of a state, without its values.
private func kind(_ state: WidgetState?) -> String {
    switch state {
    case nil: return "placeholder"
    case .openApp?: return "openApp"
    case .noRing?: return "noRing"
    case .waitingForMorning?: return "waitingForMorning"
    case .notInYet?: return "notInYet"
    case .stale?: return "stale"
    case .scores(let s)?:
        switch s.label {
        case .today: return "today"
        case .yesterday: return "yesterday"
        case .example: return "example"
        }
    }
}

private func expiryKind(_ expiry: WidgetExpiry?) -> String {
    switch expiry {
    case nil: return "none"
    case .expired?: return "expired"
    case .soon(_, let daysLeft)?: return "\(daysLeft) days"
    }
}

final class WidgetMomentTests: XCTestCase {
    func testMomentsAreTheEntryDatesWithTheirStateAndExpiry() {
        let c = cal(london)
        let s = snapshot(lastSync: at("2026-11-18T07:42"), lastFullSync: at("2026-11-18T07:42"),
                         appExpires: at("2026-11-21T19:05"),
                         days: [row("2026-11-17", 70, 72), row("2026-11-18", 81, 77)])
        for now in [at("2026-11-18T23:50"), at("2026-11-19T06:00"), at("2026-11-19T07:28")] {
            let moments = WidgetDisplay.moments(s, now: now, calendar: c)
            XCTAssertEqual(moments.map(\.date), WidgetDisplay.entryDates(s, now: now, calendar: c))
            XCTAssertEqual(moments.first?.date, now)
            for m in moments {
                XCTAssertEqual(m.state, WidgetDisplay.state(s, at: m.date, calendar: c))
                XCTAssertEqual(m.expiry, WidgetDisplay.expiry(s, at: m.date, calendar: c))
                XCTAssertEqual(m, WidgetDisplay.moment(s, at: m.date, calendar: c))
            }
        }
        // The timeline crosses the wake time: yesterday's scores, then "Last night isn't in yet".
        let night = WidgetDisplay.moments(s, now: at("2026-11-19T06:00"), calendar: c)
        XCTAssertEqual(kind(night.first?.state), "yesterday")
        XCTAssertEqual(kind(night.first { $0.date == at("2026-11-19T07:30") }?.state), "notInYet")
        // No file: one state, all along.
        let none = WidgetDisplay.moments(nil, now: at("2026-11-19T06:00"), calendar: c)
        XCTAssertFalse(none.isEmpty)
        XCTAssertTrue(none.allSatisfy { $0.state == .openApp && $0.expiry == nil })
    }

    func testPreviewMomentIsTheExampleAndNeverAnExpiryLine() {
        for (now, tz) in [(at("2026-11-19T07:33"), london), (at("2026-11-20T23:59", losAngeles), losAngeles)] {
            let m = WidgetDisplay.previewMoment(now: now, calendar: cal(tz))
            XCTAssertEqual(m.date, now)
            XCTAssertEqual(m.state, WidgetDisplay.previewState(now: now, calendar: cal(tz)))
            XCTAssertNil(m.expiry)
            XCTAssertEqual(kind(m.state), "example")
        }
    }

    func testSymbolsForTheStatesWithoutScores() {
        XCTAssertEqual(WidgetDisplay.symbol(.waitingForMorning(wakeClock: "07:30")), "moon.zzz")
        XCTAssertEqual(WidgetDisplay.symbol(.notInYet), "moon.zzz")
        XCTAssertEqual(WidgetDisplay.symbol(.stale(sinceDay: "2026-11-16")), "clock")
        XCTAssertEqual(WidgetDisplay.symbol(.noRing), "circle.circle")
        XCTAssertEqual(WidgetDisplay.symbol(.openApp), "circle.circle")
        XCTAssertNil(WidgetDisplay.symbol(WidgetDisplay.previewState(now: at("2026-11-19T08:00"), calendar: cal(london))))
    }

    func testFractionOfTheRing() {
        XCTAssertNil(WidgetDisplay.fraction(nil))
        XCTAssertEqual(WidgetDisplay.fraction(86), 0.86)
        XCTAssertEqual(WidgetDisplay.fraction(0), 0)
        XCTAssertEqual(WidgetDisplay.fraction(100), 1)
        XCTAssertEqual(WidgetDisplay.fraction(-5), 0)
        XCTAssertEqual(WidgetDisplay.fraction(140), 1)
    }

    func testTheAttentionSymbolLeadsAFairOrLowBandOnly() {
        XCTAssertNil(WidgetDisplay.attentionBand(90, calibrating: false))
        XCTAssertNil(WidgetDisplay.attentionBand(85, calibrating: false))
        XCTAssertEqual(WidgetDisplay.attentionBand(84, calibrating: false), .fair)
        XCTAssertEqual(WidgetDisplay.attentionBand(70, calibrating: false), .fair)
        XCTAssertEqual(WidgetDisplay.attentionBand(69, calibrating: false), .low)
        XCTAssertNil(WidgetDisplay.attentionBand(nil, calibrating: false))
        // While Readiness calibrates its band word is "Calibrating", with no symbol.
        XCTAssertNil(WidgetDisplay.attentionBand(60, calibrating: true))
        XCTAssertEqual(WidgetWording.band(60, calibrating: true), "Calibrating")
        XCTAssertNil(WidgetDisplay.attentionBand(nil, calibrating: true))
    }

    func testATapOpensTheDayTheTileShows() {
        let c = cal(london)
        let s = snapshot(lastSync: at("2026-11-18T07:42"), lastFullSync: at("2026-11-18T07:42"),
                         days: [row("2026-11-17", 70, 72), row("2026-11-18", 81, 77)])
        // Before the wake time: yesterday's scores, so yesterday's day.
        let before = WidgetDisplay.state(s, at: at("2026-11-19T06:00"), calendar: c)
        XCTAssertEqual(WidgetDisplay.tapDay(before), "2026-11-18")
        XCTAssertEqual(WidgetShare.requestedDay(WidgetShare.openURL(day: WidgetDisplay.tapDay(before))), "2026-11-18")
        // Today's scores: today's day.
        let today = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                             days: [row("2026-11-18", 81, 77), row("2026-11-19", 86, 90)])
        XCTAssertEqual(WidgetDisplay.tapDay(WidgetDisplay.state(today, at: at("2026-11-19T08:00"), calendar: c)),
                       "2026-11-19")
        // Everything else opens plain Today.
        XCTAssertNil(WidgetDisplay.tapDay(WidgetDisplay.state(s, at: at("2026-11-19T08:00"), calendar: c)))
        XCTAssertNil(WidgetDisplay.tapDay(WidgetDisplay.previewState(now: at("2026-11-19T08:00"), calendar: c)))
        XCTAssertNil(WidgetDisplay.tapDay(.openApp))
        XCTAssertNil(WidgetDisplay.tapDay(nil))
        XCTAssertEqual(WidgetShare.openURL(day: WidgetDisplay.tapDay(nil)).absoluteString, "roshiring://today")
    }

    func testScoreRowsAndThePlaceholderSayNoMore() {
        XCTAssertEqual(WidgetWording.scoreRow(WidgetWording.readinessName, 86), "Readiness 86")
        XCTAssertEqual(WidgetWording.scoreRow(WidgetWording.sleepName, nil), "Sleep \u{2013}")
        XCTAssertEqual(WidgetWording.spokenPlaceholder, "Roshi Ring.")
        XCTAssertFalse(WidgetWording.spokenPlaceholder.contains(where: \.isNumber))
    }

    func testTheFileIsWrittenOnlyWhenItsContentChanged() {
        let s = snapshot(lastSync: at("2026-11-19T07:42"), lastFullSync: at("2026-11-19T07:42"),
                         days: [row("2026-11-19", 86, 90)])
        XCTAssertTrue(s.differs(from: nil))
        var later = s
        later.writtenAt = at("2026-11-19T09:00")
        XCTAssertFalse(later.differs(from: s))
        var moved = later
        moved.wakeMinute = 390
        XCTAssertTrue(moved.differs(from: s))
        var rescored = later
        rescored.days[0].sleep = 91
        XCTAssertTrue(rescored.differs(from: s))
    }
}

final class WidgetOpenDayTests: XCTestCase {
    let days = ["2026-11-14", "2026-11-16", "2026-11-18", "2026-11-19"]

    func testATapChoosesItsDayOrToday() {
        XCTAssertEqual(DayNavigation.opened("2026-11-18", today: "2026-11-19", in: days), "2026-11-18")
        XCTAssertEqual(DayNavigation.opened(nil, today: "2026-11-19", in: days), "2026-11-19")
        // A day the list doesn't hold: the newest.
        XCTAssertEqual(DayNavigation.opened("2026-11-17", today: "2026-11-19", in: days), "2026-11-19")
        XCTAssertNil(DayNavigation.opened("2026-11-18", today: "2026-11-19", in: []))
    }

    func testATapBeforeTheFirstReadWinsOnce() {
        // A tap that launched the app comes before the list is read: its day is asked for.
        XCTAssertEqual(DayNavigation.kept(pending: "2026-11-18", selected: nil, shownToday: nil,
                                          freshToday: "2026-11-19"), "2026-11-18")
        XCTAssertEqual(DayNavigation.kept(pending: "2026-11-18", selected: "2026-11-16", shownToday: "2026-11-18",
                                          freshToday: "2026-11-19"), "2026-11-18")
        // Without one, the chosen day stays while today is the same day, as before.
        XCTAssertEqual(DayNavigation.kept(pending: nil, selected: "2026-11-16", shownToday: "2026-11-19",
                                          freshToday: "2026-11-19"), "2026-11-16")
        XCTAssertNil(DayNavigation.kept(pending: nil, selected: "2026-11-16", shownToday: "2026-11-18",
                                        freshToday: "2026-11-19"))
        XCTAssertNil(DayNavigation.kept(pending: nil, selected: nil, shownToday: nil, freshToday: "2026-11-19"))
    }

    // The app's list was read on 2026-11-18 and it stayed in memory overnight; on the 19th, before the wake
    // time, the tile shows "Yesterday" (the 18th). The read as the app becomes active finds today is the 19th.
    let evening = ["2026-11-14", "2026-11-16", "2026-11-18"]

    func testAWarmTapOnYesterdaySurvivesTheReadThatFollows() {
        var request = WidgetDayRequest()
        XCTAssertEqual(request.tapped("2026-11-18", today: "2026-11-18", in: evening), "2026-11-18")
        XCTAssertEqual(request.pending, "2026-11-18")
        XCTAssertEqual(request.reread(selected: "2026-11-18", shownToday: "2026-11-18", freshToday: "2026-11-19",
                                      in: days), "2026-11-18")
        XCTAssertNil(request.pending)
        // The next read (after the sync the tap starts) keeps the chosen day, now that today is the same day.
        XCTAssertEqual(request.reread(selected: "2026-11-18", shownToday: "2026-11-19", freshToday: "2026-11-19",
                                      in: days), "2026-11-18")
    }

    func testAWarmTapOnTodayMovesToTheNewToday() {
        var request = WidgetDayRequest()
        XCTAssertEqual(request.tapped(nil, today: "2026-11-18", in: evening), "2026-11-18")
        XCTAssertNil(request.pending)
        XCTAssertEqual(request.reread(selected: "2026-11-18", shownToday: "2026-11-18", freshToday: "2026-11-19",
                                      in: days), "2026-11-19")
    }

    func testTodayDropsAnEarlierRequest() {
        var request = WidgetDayRequest()
        _ = request.tapped("2026-11-16", today: nil, in: [])
        _ = request.tapped(nil, today: nil, in: [])
        XCTAssertNil(request.pending)
        XCTAssertEqual(request.reread(selected: nil, shownToday: nil, freshToday: "2026-11-19", in: days),
                       "2026-11-19")
    }

    func testTheirOwnPickWinsOverALeftOverRequest() {
        var request = WidgetDayRequest()
        _ = request.tapped("2026-11-18", today: "2026-11-18", in: evening)
        // The read as the app became active failed, so the request is still there; then they swipe back a day.
        request.picked()
        XCTAssertNil(request.pending)
        XCTAssertEqual(request.reread(selected: "2026-11-16", shownToday: "2026-11-18", freshToday: "2026-11-18",
                                      in: days), "2026-11-16")
    }

    func testAColdLaunchLandsOnTheRequestedDay() {
        var request = WidgetDayRequest()
        // No list yet: nothing to choose at once.
        XCTAssertNil(request.tapped("2026-11-18", today: nil, in: []))
        XCTAssertEqual(request.pending, "2026-11-18")
        XCTAssertEqual(request.reread(selected: nil, shownToday: nil, freshToday: "2026-11-19", in: days),
                       "2026-11-18")
        XCTAssertNil(request.pending)
        // Without a tap, a cold launch opens on today.
        var plain = WidgetDayRequest()
        XCTAssertEqual(plain.reread(selected: nil, shownToday: nil, freshToday: "2026-11-19", in: days),
                       "2026-11-19")
    }
}

final class WidgetSamplesTests: XCTestCase {
    private let expected: [(String, String, String)] = [
        ("Gallery preview", "example", "none"),
        ("Today, calibrating", "today", "none"),
        ("Today", "today", "none"),
        ("Today, no sleep recorded", "today", "none"),
        ("Yesterday, before the wake-up time", "yesterday", "none"),
        ("Before the wake-up time, no scores yet", "waitingForMorning", "none"),
        ("Last night not in yet", "notInYet", "none"),
        ("Not synced for days", "stale", "none"),
        ("No ring chosen", "noRing", "none"),
        ("Nothing to read yet", "openApp", "none"),
        ("Locked phone", "placeholder", "none"),
        ("Two days before the app stops opening", "today", "2 days"),
        ("The day before the app stops opening", "today", "1 days"),
        ("After the app stopped opening", "today", "expired"),
    ]

    func testEverySampleShowsTheStateItsTitleNames() {
        for (now, tz) in [(at("2026-11-19T08:15"), london), (at("2026-11-19T23:59"), london),
                          (at("2027-03-28T00:30"), london), (at("2026-11-02T12:00", losAngeles), losAngeles)] {
            let samples = WidgetSamples.all(now: now, calendar: cal(tz))
            XCTAssertEqual(samples.map(\.title), expected.map(\.0))
            XCTAssertEqual(samples.map { kind($0.moment?.state) }, expected.map(\.1), "\(now) \(tz)")
            XCTAssertEqual(samples.map { expiryKind($0.moment?.expiry) }, expected.map(\.2), "\(now) \(tz)")
        }
    }

    func testTheSamplesShowWhatTheirTitlesSay() {
        let c = cal(london)
        let samples = WidgetSamples.all(now: at("2026-11-19T14:00"), calendar: c)
        func moment(_ title: String) -> WidgetMoment? { samples.first { $0.title == title }?.moment }
        func footer(_ title: String) -> String? {
            moment(title).flatMap { WidgetWording.footer($0.state, $0.expiry, calendar: c, locale: en) }
        }
        XCTAssertEqual(footer("Today, calibrating"), "Calibrating · 2 of 3 nights · Readiness is a rough estimate")
        XCTAssertEqual(footer("Today"), "Synced 07:31")
        XCTAssertEqual(footer("Today, no sleep recorded"), "No sleep recorded")
        XCTAssertEqual(footer("Yesterday, before the wake-up time"), "Last night syncs after 07:30")
        // The day and time as AppExpiry writes them (Foundation's own order for the locale).
        XCTAssertEqual(footer("Two days before the app stops opening"),
                       "Works until " + AppExpiry.when(at("2026-11-21T19:05"), calendar: c, locale: en))
        XCTAssertEqual(footer("The day before the app stops opening"),
                       "Stops opening after " + AppExpiry.when(at("2026-11-20T19:05"), calendar: c, locale: en))
        XCTAssertEqual(footer("After the app stopped opening"), "Needs installing again from your Mac")
        if let m = moment("The day before the app stops opening") {
            XCTAssertEqual(WidgetWording.smallHeader(m.state, m.expiry), "Needs your Mac")
        }
        XCTAssertEqual(moment("Not synced for days")?.state, .stale(sinceDay: "2026-11-16"))
        XCTAssertEqual(moment("Before the wake-up time, no scores yet")?.state, .waitingForMorning(wakeClock: "07:30"))
        // Yesterday's tile is yesterday's day, and its tap opens it.
        XCTAssertEqual(WidgetDisplay.tapDay(moment("Yesterday, before the wake-up time")?.state), "2026-11-18")
        // The made-up numbers only.
        for sample in samples {
            guard case .scores(let s)? = sample.moment?.state else { continue }
            XCTAssertTrue([86, nil].contains(s.readiness), sample.title)
            XCTAssertTrue([90, nil].contains(s.sleep), sample.title)
        }
    }

    func testPagesHoldEverySampleOnce() {
        let c = cal(london)
        let now = at("2026-11-19T08:15")
        let all = WidgetSamples.all(now: now, calendar: c)
        XCTAssertEqual(WidgetSamples.pages(.small).count, 3)    // tools/ios_screenshots.sh takes these
        XCTAssertEqual(WidgetSamples.pages(.medium).count, 4)
        XCTAssertEqual(WidgetSamples.pages(.lockScreen).count, 4)
        for size in [WidgetSamples.Size.small, .medium, .lockScreen] {
            let pages = WidgetSamples.pages(size).map { WidgetSamples.samples(on: $0, now: now, calendar: c) }
            XCTAssertEqual(pages.flatMap { $0 }, all)
            XCTAssertTrue(pages.allSatisfy { !$0.isEmpty && $0.count <= WidgetSamples.perPage(size) })
        }
        XCTAssertEqual(WidgetSamples.perPage(.small), 6)
        XCTAssertEqual(WidgetSamples.perPage(.medium), 4)
        XCTAssertEqual(WidgetSamples.perPage(.lockScreen), 4)
        XCTAssertTrue(WidgetSamples.samples(on: .init(size: .small, index: 3), now: now, calendar: c).isEmpty)
        XCTAssertTrue(WidgetSamples.samples(on: .init(size: .small, index: -1), now: now, calendar: c).isEmpty)
    }

    func testScreenNames() {
        XCTAssertEqual(WidgetSamples.page(screen: "widget"), .init(size: .small, index: 0))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-1"), .init(size: .small, index: 0))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-3"), .init(size: .small, index: 2))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-medium"), .init(size: .medium, index: 0))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-medium-4"), .init(size: .medium, index: 3))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-lock"), .init(size: .lockScreen, index: 0))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-lock-1"), .init(size: .lockScreen, index: 0))
        XCTAssertEqual(WidgetSamples.page(screen: "widget-lock-4"), .init(size: .lockScreen, index: 3))
        for name in ["widget-file", "widget-4", "widget-medium-5", "widget-0", "widget-", "widgets", "widget-2a",
                     "widget--2", "widget-medium-", "widget-medium-x", "widget-+2", "trends", "",
                     "widget-lock-5", "widget-lock-0", "widget-lock-", "widget-locks", "widget-lock-medium"] {
            XCTAssertNil(WidgetSamples.page(screen: name), name)
        }
    }

    func testSampleTitlesArePlain() {
        for sample in WidgetSamples.all(now: at("2026-11-19T08:15"), calendar: cal(london)) {
            XCTAssertFalse(sample.title.contains("\u{2014}"), sample.title)
            XCTAssertFalse(sample.title.lowercased().contains("docto" + "r"), sample.title)
        }
    }
}
