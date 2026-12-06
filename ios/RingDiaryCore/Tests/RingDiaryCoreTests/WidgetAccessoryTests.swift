// The widget's Lock Screen faces (WidgetAccessory.swift): exact texts for every state, the placeholder without
// numbers, the yesterday marker, the expiry, VoiceOver and the lengths each face has room for. Synthetic data
// only, fixed instants, and calendars in Europe/London and America/Los_Angeles: never the system clock or the
// system time zone.
import Foundation
import XCTest
@testable import RingDiaryCore

private let london = TimeZone(identifier: "Europe/London")!
private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
private let en = Locale(identifier: "en_GB")
private let us = Locale(identifier: "en_US")

private func cal(_ tz: TimeZone) -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = tz
    return c
}

private func at(_ text: String, _ tz: TimeZone = london) -> Date {
    WallClock.date(text, timeZone: tz)!
}

private func scores(_ label: WidgetScores.Label, _ readiness: Int?, _ sleep: Int?, calibrating: Bool = false,
                    night: Bool = true) -> WidgetState {
    .scores(WidgetScores(label: label, day: label == .example ? nil : "2026-11-19", readiness: readiness,
                         sleep: sleep, calibrating: calibrating, calibrationNights: calibrating ? 2 : nil,
                         night: night, syncedClock: night ? "07:42" : nil, wakeClock: "07:30"))
}

private let expires = at("2026-11-20T19:05")

/// Every state the faces draw, the placeholder (nil) first.
private func allStates(_ now: Date) -> [WidgetState?] {
    var states: [WidgetState?] = [nil, .openApp, .noRing, .notInYet, .waitingForMorning(wakeClock: "06:30"),
                                  .waitingForMorning(wakeClock: "10:00"), .stale(sinceDay: "2026-11-16"),
                                  .stale(sinceDay: "2026-09-30"),
                                  WidgetDisplay.previewState(now: now, calendar: cal(london))]
    for label in [WidgetScores.Label.today, .yesterday, .example] {
        for (readiness, sleep) in [(nil, nil), (0, 5), (50, 75), (86, 90), (100, 100)] as [(Int?, Int?)] {
            for calibrating in [false, true] {
                states.append(scores(label, readiness, sleep, calibrating: calibrating))
            }
        }
    }
    return states
}

private let allExpiries: [WidgetExpiry?] = [nil, .soon(expires, daysLeft: 2), .soon(expires, daysLeft: 1),
                                            .soon(expires, daysLeft: 0), .expired]

final class WidgetAccessoryTests: XCTestCase {
    private let c = cal(london)

    func testNeedsYourMacFromOneDayLeft() {
        XCTAssertFalse(WidgetAccessory.needsYourMac(nil))
        XCTAssertFalse(WidgetAccessory.needsYourMac(.soon(expires, daysLeft: 2)))
        XCTAssertTrue(WidgetAccessory.needsYourMac(.soon(expires, daysLeft: 1)))
        XCTAssertTrue(WidgetAccessory.needsYourMac(.soon(expires, daysLeft: 0)))
        XCTAssertTrue(WidgetAccessory.needsYourMac(.expired))
        // The small home screen face says it at the same moments.
        for expiry in allExpiries {
            XCTAssertEqual(WidgetWording.smallHeader(.notInYet, expiry) == "Needs your Mac",
                           WidgetAccessory.needsYourMac(expiry))
        }
    }

    func testTheRoundFace() {
        typealias C = WidgetAccessory.Circular
        XCTAssertEqual(WidgetAccessory.circular(nil), C(fraction: 0, number: "\u{2013}", marker: nil, symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.today, 86, 90)),
                       C(fraction: 0.86, number: "86", marker: nil, symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.today, 86, 90, calibrating: true)),
                       C(fraction: 0.86, number: "86", marker: nil, symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.yesterday, 81, 77)),
                       C(fraction: 0.81, number: "81", marker: "Yesterday", symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.example, 86, 90)),
                       C(fraction: 0.86, number: "86", marker: "Example", symbol: nil))
        // A missing Readiness: an empty ring and the en dash, still marked when it is yesterday's.
        XCTAssertEqual(WidgetAccessory.circular(scores(.today, nil, 90)),
                       C(fraction: 0, number: "\u{2013}", marker: nil, symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.yesterday, nil, 77)),
                       C(fraction: 0, number: "\u{2013}", marker: "Yesterday", symbol: nil))
        XCTAssertEqual(WidgetAccessory.circular(scores(.today, 100, 90)).fraction, 1)
        XCTAssertEqual(WidgetAccessory.circular(scores(.today, 0, 90)).fraction, 0)
        // The states without scores: their symbol, no ring and no number.
        for (state, symbol) in [(WidgetState.openApp, "circle.circle"), (.noRing, "circle.circle"),
                                (.waitingForMorning(wakeClock: "07:30"), "moon.zzz"), (.notInYet, "moon.zzz"),
                                (.stale(sinceDay: "2026-11-16"), "clock")] {
            XCTAssertEqual(WidgetAccessory.circular(state), C(fraction: 0, number: nil, marker: nil, symbol: symbol))
        }
    }

    func testTheRectangularFace() {
        typealias R = WidgetAccessory.Rectangular
        func rect(_ state: WidgetState?, _ expiry: WidgetExpiry? = nil) -> R {
            WidgetAccessory.rectangular(state, expiry, locale: en)
        }
        XCTAssertEqual(rect(nil), R(header: nil, lines: ["Readiness \u{2013}", "Sleep \u{2013}"]))
        XCTAssertEqual(rect(nil, .expired), R(header: nil, lines: ["Readiness \u{2013}", "Sleep \u{2013}"]))
        XCTAssertEqual(rect(scores(.today, 86, 90)), R(header: "Today", lines: ["Readiness 86", "Sleep 90"]))
        XCTAssertEqual(rect(scores(.today, 86, nil, night: false)),
                       R(header: "Today", lines: ["Readiness 86", "Sleep \u{2013}"]))
        XCTAssertEqual(rect(scores(.yesterday, 81, 77)), R(header: "Yesterday", lines: ["Readiness 81", "Sleep 77"]))
        XCTAssertEqual(rect(scores(.example, 86, 90)), R(header: "Example", lines: ["Readiness 86", "Sleep 90"]))
        // Near the app's expiry: today's header says so; yesterday's keeps its header, so it is never read as today's.
        XCTAssertEqual(rect(scores(.today, 86, 90), .soon(expires, daysLeft: 2)),
                       R(header: "Today", lines: ["Readiness 86", "Sleep 90"]))
        for expiry in [WidgetExpiry.soon(expires, daysLeft: 1), .soon(expires, daysLeft: 0), .expired] {
            XCTAssertEqual(rect(scores(.today, 86, 90), expiry),
                           R(header: "Needs your Mac", lines: ["Readiness 86", "Sleep 90"]))
            XCTAssertEqual(rect(scores(.yesterday, 81, 77), expiry),
                           R(header: "Yesterday", lines: ["Readiness 81", "Sleep 77"]))
            XCTAssertEqual(rect(.notInYet, expiry), R(header: "Needs your Mac", lines: ["Last night isn't in yet"]))
        }
        let day = DashboardWording.longDay("2026-11-16", locale: en)
        XCTAssertEqual(rect(.openApp), R(header: "Roshi Ring", lines: ["Open the app to show your scores"]))
        XCTAssertEqual(rect(.noRing), R(header: "Roshi Ring", lines: ["Scores appear after the first sync"]))
        XCTAssertEqual(rect(.waitingForMorning(wakeClock: "07:30")),
                       R(header: "Roshi Ring", lines: ["Last night syncs after 07:30"]))
        XCTAssertEqual(rect(.notInYet), R(header: "Roshi Ring", lines: ["Last night isn't in yet"]))
        XCTAssertEqual(rect(.stale(sinceDay: "2026-11-16")), R(header: "Roshi Ring", lines: ["Not synced since " + day]))
        XCTAssertEqual(rect(.notInYet, .soon(expires, daysLeft: 2)),
                       R(header: "Roshi Ring", lines: ["Last night isn't in yet"]))
    }

    func testTheOneLineFace() {
        func line(_ state: WidgetState?, _ expiry: WidgetExpiry? = nil, _ locale: Locale = en) -> String {
            WidgetAccessory.inline(state, expiry, locale: locale)
        }
        XCTAssertEqual(WidgetAccessory.separator, " \u{00B7} ")
        XCTAssertEqual(line(nil), "Readiness \u{2013} \u{00B7} Sleep \u{2013}")
        XCTAssertEqual(line(nil, .expired), "Readiness \u{2013} \u{00B7} Sleep \u{2013}")
        XCTAssertEqual(line(scores(.today, 86, 90)), "Readiness 86 \u{00B7} Sleep 90")
        XCTAssertEqual(line(scores(.today, 86, 90)), "Readiness 86 · Sleep 90")
        XCTAssertEqual(line(scores(.today, nil, 90)), "Readiness \u{2013} \u{00B7} Sleep 90")
        XCTAssertEqual(line(scores(.today, 100, 100)), "Readiness 100 \u{00B7} Sleep 100")
        XCTAssertEqual(line(scores(.yesterday, 81, 77)), "Yesterday: Readiness 81")
        XCTAssertEqual(line(scores(.yesterday, nil, 77)), "Yesterday: Readiness \u{2013}")
        XCTAssertEqual(line(scores(.example, 86, 90)), "Example: Readiness 86")
        XCTAssertEqual(line(scores(.today, 86, 90), .soon(expires, daysLeft: 2)), "Readiness 86 \u{00B7} Sleep 90")
        for expiry in [WidgetExpiry.soon(expires, daysLeft: 1), .soon(expires, daysLeft: 0), .expired] {
            XCTAssertEqual(line(scores(.today, 86, 90), expiry), "Needs your Mac")
            XCTAssertEqual(line(scores(.yesterday, 81, 77), expiry), "Needs your Mac")
            XCTAssertEqual(line(.openApp, expiry), "Needs your Mac")
        }
        XCTAssertEqual(line(.openApp), "Open Roshi Ring")
        XCTAssertEqual(line(.noRing), "No scores yet")
        XCTAssertEqual(line(.waitingForMorning(wakeClock: "07:30")), "Scores after 07:30")
        XCTAssertEqual(line(.notInYet), "Last night isn't in yet")
        XCTAssertEqual(line(.stale(sinceDay: "2026-11-16")),
                       "Last sync " + DashboardWording.longDay("2026-11-16", locale: en))
        XCTAssertEqual(line(.stale(sinceDay: "2026-11-16"), nil, us),
                       "Last sync " + DashboardWording.longDay("2026-11-16", locale: us))
    }

    func testVoiceOverSaysWhatEachFaceShows() {
        let today = scores(.today, 86, 90, calibrating: true)
        let when = AppExpiry.when(expires, calendar: c, locale: en)
        // The round face: Readiness only, then the expiry line.
        XCTAssertEqual(WidgetAccessory.spoken(.circular, today, nil, calendar: c, locale: en),
                       "Roshi Ring. Today. Readiness 86, good, calibrating: a rough estimate.")
        XCTAssertEqual(WidgetAccessory.spoken(.circular, scores(.yesterday, 81, 77), nil, calendar: c, locale: en),
                       "Roshi Ring. Yesterday. Readiness 81, fair.")
        XCTAssertEqual(WidgetAccessory.spoken(.circular, scores(.yesterday, nil, 77), nil, calendar: c, locale: en),
                       "Roshi Ring. Yesterday. Readiness, no score yet.")
        XCTAssertEqual(WidgetAccessory.spoken(.circular, scores(.today, 86, 90), .soon(expires, daysLeft: 1),
                                              calendar: c, locale: en),
                       "Roshi Ring. Today. Readiness 86, good. Stops opening after \(when).")
        XCTAssertEqual(WidgetAccessory.spoken(.circular, .notInYet, nil, calendar: c, locale: en),
                       "Roshi Ring. Last night isn't in yet. Tap to load it.")
        // The rectangular and one-line faces: the home screen faces' sentence.
        for face in [WidgetAccessory.Face.rectangular, .inline] {
            for state in allStates(at("2026-11-19T08:15")).compactMap({ $0 }) {
                for expiry in allExpiries {
                    XCTAssertEqual(WidgetAccessory.spoken(face, state, expiry, calendar: c, locale: en),
                                   WidgetWording.spoken(state, expiry, calendar: c, locale: en))
                }
            }
        }
        XCTAssertEqual(WidgetAccessory.spoken(.rectangular, today, nil, calendar: c, locale: en),
                       "Roshi Ring. Today. Readiness 86, good, calibrating: a rough estimate. Sleep 90, good. Synced 07:42.")
        // The placeholder says no number, on every face.
        for face in [WidgetAccessory.Face.circular, .rectangular, .inline] {
            for expiry in allExpiries {
                XCTAssertEqual(WidgetAccessory.spoken(face, nil, expiry, calendar: c, locale: en), "Roshi Ring.")
            }
        }
    }

    func testThePlaceholderShowsNoNumberOnAnyFace() {
        for expiry in allExpiries {
            for locale in [en, us] {
                let circular = WidgetAccessory.circular(nil)
                let rect = WidgetAccessory.rectangular(nil, expiry, locale: locale)
                var texts = [WidgetAccessory.inline(nil, expiry, locale: locale)] + rect.lines
                texts += [circular.number, circular.marker, rect.header].compactMap { $0 }
                for text in texts {
                    XCTAssertNil(text.rangeOfCharacter(from: .decimalDigits), text)
                }
                XCTAssertEqual(circular.fraction, 0)
                XCTAssertNil(rect.header)
            }
        }
    }

    func testAScoreThatIsNotTodaysIsAlwaysMarked() {
        for state in allStates(at("2026-11-19T08:15")) {
            guard case .scores(let s)? = state, s.label != .today else { continue }
            let marker = WidgetWording.header(s)
            XCTAssertEqual(WidgetAccessory.circular(state).marker, marker)
            for expiry in allExpiries {
                XCTAssertEqual(WidgetAccessory.rectangular(state, expiry, locale: en).header, marker)
                let line = WidgetAccessory.inline(state, expiry, locale: en)
                XCTAssertTrue(line.hasPrefix(marker + ": ") || line == "Needs your Mac", line)
                // The small home screen face too.
                XCTAssertEqual(WidgetWording.smallHeader(.scores(s), expiry), marker)
            }
        }
    }

    /// Near the app's expiry the small home screen face says "Needs your Mac" in place of "Today" and over the
    /// states without scores, never in place of "Yesterday" or "Example", so yesterday's scores are never read
    /// as today's. VoiceOver still says the expiry line.
    func testTheSmallFaceKeepsTheMarkerNearTheExpiry() {
        let preview = WidgetDisplay.previewState(now: at("2026-11-19T08:15"), calendar: c)
        for expiry in [WidgetExpiry.soon(expires, daysLeft: 1), .soon(expires, daysLeft: 0), .expired] {
            XCTAssertEqual(WidgetWording.smallHeader(scores(.yesterday, 81, 77), expiry), "Yesterday")
            XCTAssertEqual(WidgetWording.smallHeader(scores(.yesterday, nil, nil), expiry), "Yesterday")
            XCTAssertEqual(WidgetWording.smallHeader(scores(.example, 86, 90), expiry), "Example")
            XCTAssertEqual(WidgetWording.smallHeader(preview, expiry), "Example")
            XCTAssertEqual(WidgetWording.smallHeader(scores(.today, 86, 90), expiry), "Needs your Mac")
            for state in [WidgetState.notInYet, .openApp, .noRing, .stale(sinceDay: "2026-11-16"),
                          .waitingForMorning(wakeClock: "07:30")] {
                XCTAssertEqual(WidgetWording.smallHeader(state, expiry), "Needs your Mac")
            }
            let line = WidgetWording.expiryLine(expiry, calendar: c, locale: en)
            let spoken = WidgetWording.spoken(scores(.yesterday, 81, 77), expiry, calendar: c, locale: en)
            XCTAssertTrue(spoken.hasPrefix("Roshi Ring. Yesterday. Readiness 81, fair."), spoken)
            XCTAssertTrue(spoken.hasSuffix(" " + line + "."), spoken)
        }
        XCTAssertEqual(WidgetWording.smallHeader(scores(.yesterday, 81, 77), .soon(expires, daysLeft: 2)), "Yesterday")
        XCTAssertEqual(WidgetWording.smallHeader(scores(.today, 86, 90), .soon(expires, daysLeft: 2)), "Today")
        XCTAssertNil(WidgetWording.smallHeader(.notInYet, .soon(expires, daysLeft: 2)))
    }

    /// Every sample of the gallery, as its three faces show it on the day of the samples.
    func testTheGallerySamplesOnTheLockScreen() {
        let samples = WidgetSamples.all(now: at("2026-11-19T14:00"), calendar: c)
        let day = DashboardWording.longDay("2026-11-16", locale: en)
        let dash = "\u{2013}"
        let expected: [(String, String, String?, [String], String)] = [
            ("Gallery preview", "86 Example", "Example", ["Readiness 86", "Sleep 90"], "Example: Readiness 86"),
            ("Today, calibrating", "86", "Today", ["Readiness 86", "Sleep 90"], "Readiness 86 · Sleep 90"),
            ("Today", "86", "Today", ["Readiness 86", "Sleep 90"], "Readiness 86 · Sleep 90"),
            ("Today, no sleep recorded", "86", "Today", ["Readiness 86", "Sleep " + dash],
             "Readiness 86 · Sleep " + dash),
            ("Yesterday, before the wake-up time", "86 Yesterday", "Yesterday", ["Readiness 86", "Sleep 90"],
             "Yesterday: Readiness 86"),
            ("Before the wake-up time, no scores yet", "moon.zzz", "Roshi Ring", ["Last night syncs after 07:30"],
             "Scores after 07:30"),
            ("Last night not in yet", "moon.zzz", "Roshi Ring", ["Last night isn't in yet"], "Last night isn't in yet"),
            ("Not synced for days", "clock", "Roshi Ring", ["Not synced since " + day], "Last sync " + day),
            ("No ring chosen", "circle.circle", "Roshi Ring", ["Scores appear after the first sync"], "No scores yet"),
            ("Nothing to read yet", "circle.circle", "Roshi Ring", ["Open the app to show your scores"],
             "Open Roshi Ring"),
            ("Locked phone", dash, nil, ["Readiness " + dash, "Sleep " + dash], "Readiness – · Sleep –"),
            ("Two days before the app stops opening", "86", "Today", ["Readiness 86", "Sleep 90"],
             "Readiness 86 · Sleep 90"),
            ("The day before the app stops opening", "86", "Needs your Mac", ["Readiness 86", "Sleep 90"],
             "Needs your Mac"),
            ("After the app stopped opening", "86", "Needs your Mac", ["Readiness 86", "Sleep 90"], "Needs your Mac"),
        ]
        XCTAssertEqual(samples.map(\.title), expected.map(\.0))
        for (sample, (title, round, header, lines, line)) in zip(samples, expected) {
            let state = sample.moment?.state
            let expiry = sample.moment?.expiry
            let circular = WidgetAccessory.circular(state)
            let shown = circular.symbol ?? [circular.number, circular.marker].compactMap { $0 }.joined(separator: " ")
            XCTAssertEqual(shown, round, title)
            XCTAssertEqual(WidgetAccessory.rectangular(state, expiry, locale: en),
                           WidgetAccessory.Rectangular(header: header, lines: lines), title)
            XCTAssertEqual(WidgetAccessory.inline(state, expiry, locale: en), line, title)
        }
    }

    /// Each text fits its face: the one-line face at most 25 characters (so a number is never cut off), the
    /// rectangular header 14, its score rows 13 and its sentence 36 (two lines), the round face's number 3 and
    /// its marker 9. Plain wording: no em dash, none of the words kept out below, no AM or PM.
    func testEveryTextFitsItsFaceAndIsPlain() {
        let banned = try! NSRegularExpression(
            // One letter of some words in brackets, so this file does not hold the words it keeps out.
            pattern: #"(?i)\b(diag[n]os\w*|disease\w*|illness\w*|treat|treatment|symptom\w*|"#
                + #"medica[l] advice|docto[r]\w*)\b"#)
        var texts: [String] = []
        for tz in [london, losAngeles] {
            for locale in [en, us] {
                for state in allStates(at("2026-11-19T08:15", tz)) {
                    let circular = WidgetAccessory.circular(state)
                    if let number = circular.number { XCTAssertLessThanOrEqual(number.count, 3, number) }
                    if let marker = circular.marker { XCTAssertLessThanOrEqual(marker.count, 9, marker) }
                    texts += [circular.number, circular.marker].compactMap { $0 }
                    for expiry in allExpiries {
                        let line = WidgetAccessory.inline(state, expiry, locale: locale)
                        XCTAssertLessThanOrEqual(line.count, 25, line)
                        let rect = WidgetAccessory.rectangular(state, expiry, locale: locale)
                        if let header = rect.header { XCTAssertLessThanOrEqual(header.count, 14, header) }
                        let limit = rect.lines.count == 2 ? 13 : 36
                        XCTAssertTrue(rect.lines.count == 1 || rect.lines.count == 2, "\(rect)")
                        for text in rect.lines { XCTAssertLessThanOrEqual(text.count, limit, text) }
                        texts += [line] + rect.lines + [rect.header].compactMap { $0 }
                        for face in [WidgetAccessory.Face.circular, .rectangular, .inline] {
                            texts.append(WidgetAccessory.spoken(face, state, expiry, calendar: cal(tz),
                                                                locale: locale))
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(texts.count, 1000)
        for text in texts {
            XCTAssertFalse(text.contains("\u{2014}"), text)
            XCTAssertNil(banned.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), text)
            XCTAssertNil(text.range(of: #"(?i)\b[ap]\.?m\b"#, options: .regularExpression), text)
        }
    }
}
