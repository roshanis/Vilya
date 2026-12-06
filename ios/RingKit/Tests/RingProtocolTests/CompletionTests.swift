// RingProtocolTests: completion markers, per command.
// Source of truth: docs/PROTOCOL.md §2, §3, §5, §6 and §8. Hand-made reply packets with synthetic values.
import Foundation
import XCTest
@testable import RingProtocol
import RingTime

final class CompletionTests: XCTestCase {
    /// Feeds packets in order and returns the dispositions.
    private func feed(_ tracker: inout ReplyTracker, _ texts: [String]) -> [ReplyDisposition] {
        texts.map { tracker.accept(packet($0)) }
    }

    func testRules() {
        XCTAssertEqual(RingCommand.battery.completionRule, .singleReply(id: 0x03, replyOptional: false))
        XCTAssertEqual(RingCommand.settingsRead(.spo2).completionRule, .singleReply(id: 0x2C, replyOptional: false))
        XCTAssertEqual(RingCommand.settingsWrite(.hrv(enabled: true)).completionRule,
                       .singleReply(id: 0x38, replyOptional: true))
        XCTAssertEqual(RingCommand.setTime(RingDayFixture.second("2026-11-15T22:00:05"), language: .english).completionRule,
                       .singleReply(id: 0x01, replyOptional: true))
        XCTAssertEqual(RingCommand.liveStop(.spo2).completionRule, .singleReply(id: 0x6A, replyOptional: true))
        XCTAssertEqual(RingCommand.activity(daysAgo: 1).completionRule, .activity)
        XCTAssertEqual(RingCommand.hrLog(day: RingDayFixture.day("2026-11-15")).completionRule, .heartRateLog)
        XCTAssertEqual(RingCommand.stress.completionRule, .endMarker(id: 0x37))
        XCTAssertEqual(RingCommand.hrv(daysAgo: 0).completionRule, .endMarker(id: 0x39))
        XCTAssertEqual(RingCommand.v2(.sleep).completionRule, .bigDataFrame(.sleep))
        XCTAssertEqual(RingCommand.v2(.spo2).completionRule, .bigDataFrame(.spo2))
        XCTAssertEqual(RingCommand.v2(.temperature).completionRule, .bigDataDayFrames(.temperature))
        XCTAssertEqual(RingCommand.liveStart(.heartRate).completionRule, .liveStream(.heartRate))
    }

    func testBatteryIsOneReply() {
        var t = ReplyTracker(command: .battery)
        XCTAssertEqual(t.rule, .singleReply(id: 0x03, replyOptional: false))
        XCTAssertEqual(feed(&t, ["73 0C 50 00", "2F F4", "43 FF", "03 55 01", "03 54 01"]),
                       [.unrelated, .unrelated, .unrelated, .complete, .unrelated])
        XCTAssertEqual(t.state, .complete)
        XCTAssertTrue(t.isFinished)
        XCTAssertEqual(t.acceptedCount, 1)
    }

    func testErrorReplyEndsTheRequest() {
        var t = ReplyTracker(command: .activity(daysAgo: 2))
        XCTAssertEqual(feed(&t, ["83", "C3 01"]), [.unrelated, .failed(.errorReply(id: 0xC3))])
        XCTAssertEqual(t.state, .failed(.errorReply(id: 0xC3)))
        XCTAssertTrue(t.isFinished)
        XCTAssertEqual(t.accept(packet("43 FF")), .unrelated)
    }

    func testActivityNoData() {
        var t = ReplyTracker(command: .activity(daysAgo: 0))
        XCTAssertEqual(t.accept(packet("43 FF")), .complete)
    }

    func testActivitySequenceEndsWhenIndexIsTotalMinusOne() {
        // §6.1: header F0, then data packets with BCD date, slot, index, total.
        var t = ReplyTracker(command: .activity(daysAgo: 0))
        XCTAssertEqual(feed(&t, [
            "43 F0 03 01",
            "43 26 11 15 20 00 03 0C 00 64 00 46 00",
            "73 04",
            "43 26 11 15 24 01 03 0C 00 64 00 46 00",
            "43 26 11 15 28 02 03 0C 00 64 00 46 00",
        ]), [.part, .part, .unrelated, .part, .complete])
        XCTAssertEqual(t.acceptedCount, 4)
    }

    func testActivityLostPacketsStillEndOnTheLastOne() {
        var t = ReplyTracker(command: .activity(daysAgo: 1))
        XCTAssertEqual(feed(&t, ["43 F0 05 01", "43 26 11 14 00 00 05", "43 26 11 14 3C 04 05"]),
                       [.part, .part, .complete])
    }

    func testActivityCorruptLastPacketDoesNotEndTheSequence() {
        // §6.1: a non-BCD date byte or a slot index of 96 or more means the packet is corrupt.
        var t = ReplyTracker(command: .activity(daysAgo: 0))
        XCTAssertEqual(feed(&t, ["43 F0 02 01", "43 26 1A 15 00 01 02", "43 26 11 15 60 01 02",
                                 "43 26 11 15 00 01 00", "43 26 11 15 5F 01 02"]),
                       [.part, .part, .part, .part, .complete])
    }

    func testHeartRateLogNoData() {
        var t = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(t.accept(packet("15 FF")), .complete)
    }

    func testHeartRateLogEndsAtHeaderTotalMinusOne() {
        // §6.2: header 00 with byte 2 = total packets (header included), then sub-indices 1, 2, …
        var t = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(feed(&t, ["15 00 04 05", "15 01 00 F6 F8 6A 3C 3D", "15 02 40", "15 03 41"]),
                       [.part, .part, .part, .complete])
    }

    func testHeartRateLogLostMiddlePacket() {
        var t = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(feed(&t, ["15 00 04 05", "15 01", "15 03"]), [.part, .part, .complete])
    }

    func testHeartRateLogWithoutHeaderWaits() {
        // PROTOCOL.md gives the total only in the header: without it the reply waits for the timeout.
        var t = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(feed(&t, ["15 01", "15 02", "15 03"]), [.part, .part, .part])
        XCTAssertFalse(t.isFinished)
    }

    func testHeartRateLogHeaderTotals() {
        var one = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(one.accept(packet("15 00 01 05")), .complete)
        var zero = ReplyTracker(command: .hrLog(day: RingDayFixture.day("2026-11-14")))
        XCTAssertEqual(zero.accept(packet("15 00 00 05")), .part)
        XCTAssertFalse(zero.isFinished)
    }

    func testStressEndsOnlyOnFF() {
        // §6.3: 00 header, 01…04 data, FF no data or end of data.
        var t = ReplyTracker(command: .stress)
        XCTAssertEqual(feed(&t, ["37 00 05", "37 01 1E 20", "37 02 21", "39 FF", "37 03 22"]),
                       [.part, .part, .part, .unrelated, .part])
        XCTAssertFalse(t.coversWholeDay)
        XCTAssertEqual(t.accept(packet("37 04 23")), .part)
        XCTAssertTrue(t.coversWholeDay)
        XCTAssertFalse(t.isFinished)
        XCTAssertEqual(t.accept(packet("37 FF")), .complete)
    }

    func testHRVNoData() {
        var t = ReplyTracker(command: .hrv(daysAgo: 3))
        XCTAssertEqual(feed(&t, ["37 FF", "39 FF"]), [.unrelated, .complete])
        XCTAssertFalse(t.coversWholeDay)
    }

    func testSettingsReplies() {
        var read = ReplyTracker(command: .settingsRead(.temperature))
        XCTAssertEqual(feed(&read, ["16 01 01 05", "3A 03 01 01"]), [.unrelated, .complete])
        var write = ReplyTracker(command: .settingsWrite(.heartRate(enabled: true, intervalMinutes: 10)))
        XCTAssertEqual(feed(&write, ["96", "16 02"]), [.failed(.errorReply(id: 0x96)), .unrelated])
    }

    func testSetTimeAndLiveStop() {
        var clock = ReplyTracker(command: .setTime(RingDayFixture.second("2026-11-15T22:00:05"), language: .english))
        XCTAssertEqual(feed(&clock, ["03 50", "01"]), [.unrelated, .complete])
        var stop = ReplyTracker(command: .liveStop(.heartRate))
        XCTAssertEqual(stop.accept(packet("6A 01")), .complete)
    }

    func testLiveReadingsNeverComplete() {
        var t = ReplyTracker(command: .liveStart(.heartRate))
        XCTAssertEqual(feed(&t, ["69 01 00 48", "69 03 00 62", "69 01 01 00", "69 01 00 49", "6A 01"]),
                       [.reading, .unrelated, .reading, .reading, .unrelated])
        XCTAssertFalse(t.isFinished)
        XCTAssertEqual(t.acceptedCount, 3)
        XCTAssertEqual(t.accept(packet("E9")), .failed(.errorReply(id: 0xE9)))
    }

    func testV2RequestIsEndedByAFrameOfItsType() throws {
        var t = ReplyTracker(command: .v2(.sleep))
        XCTAssertEqual(t.accept(packet("27 00")), .unrelated)       // UART packets never answer V2
        let spo2 = try BigDataFrame(validating: bytes("BC 2A 00 00 FF FF"))
        XCTAssertEqual(t.accept(.frame(spo2)), .unrelated)          // a late reply of another type
        XCTAssertEqual(t.accept(.discarded(byteCount: 3)), .unrelated)
        XCTAssertEqual(t.accept(.corruptFrame(typeByte: 0x25, declaredCRC: 1, computedCRC: 2)), .unrelated)
        let sleep = try BigDataFrame(validating: bytes("BC 27 01 00 BF 40 00"))
        XCTAssertEqual(t.accept(.frame(sleep)), .complete)
        XCTAssertEqual(t.accept(.frame(sleep)), .unrelated)
    }

    func testV2CorruptFrameOfTheRequestedTypeFails() {
        // A one-frame reply (sleep, SpO2) fails on its corrupt frame at once.
        var t = ReplyTracker(command: .v2(.spo2))
        XCTAssertEqual(t.accept(.corruptFrame(typeByte: 0x2A, declaredCRC: 1, computedCRC: 2)),
                       .failed(.corruptFrame(typeByte: 0x2A)))
        XCTAssertEqual(t.state, .failed(.corruptFrame(typeByte: 0x2A)))
        XCTAssertNil(t.corruptFrame)
    }

    /// One temperature day block (§7.2): days_ago, parameter 0x1E, 48 half-hour values.
    private func temperatureDay(_ daysAgo: UInt8) -> [UInt8] {
        [daysAgo, 0x1E] + [UInt8](repeating: 160, count: 48)
    }

    func testTemperatureTakesOneFramePerDayUntilToday() throws {
        // The R09 sends three frames, days_ago 02, 01 and 00. Only the frame for today ends the reply.
        var t = ReplyTracker(command: .v2(.temperature))
        XCTAssertFalse(t.endsOnQuiet)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(2)))), .part)
        XCTAssertTrue(t.endsOnQuiet)
        XCTAssertFalse(t.isFinished)
        XCTAssertEqual(t.accept(.discarded(byteCount: 2)), .unrelated)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(validating: bytes("BC 2A 00 00 FF FF")))), .unrelated)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(1)))), .part)
        XCTAssertFalse(t.isFinished)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(0)))), .complete)
        XCTAssertEqual(t.state, .complete)
        XCTAssertEqual(t.acceptedCount, 3)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(0)))), .unrelated)
    }

    func testTemperatureInOneFrameStillEndsAtOnce() throws {
        // All days in one frame, oldest first, ending with today's block.
        var all = ReplyTracker(command: .v2(.temperature))
        let days = try BigDataFrame(typeByte: 0x25, payload: temperatureDay(2) + temperatureDay(1) + temperatureDay(0))
        XCTAssertEqual(all.accept(.frame(days)), .complete)
        // Today's block alone.
        var today = ReplyTracker(command: .v2(.temperature))
        XCTAssertEqual(today.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(0)))), .complete)
        // The empty reply `00 1E` (§7.2), and a payload of length 0.
        var empty = ReplyTracker(command: .v2(.temperature))
        XCTAssertEqual(empty.accept(.frame(try BigDataFrame(validating: bytes("BC 25 02 00 81 B8 00 1E")))), .complete)
        var none = ReplyTracker(command: .v2(.temperature))
        XCTAssertEqual(none.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: []))), .complete)
    }

    func testACorruptTemperatureFrameFailsTheReplyOnlyOnceTheRingHasSentToday() throws {
        // The ring still sends the days after a corrupt frame, so the reply goes on to the frame for
        // today and fails there; the request is then sent again with nothing of this answer left to come.
        var t = ReplyTracker(command: .v2(.temperature))
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(2)))), .part)
        XCTAssertEqual(t.accept(.corruptFrame(typeByte: 0x25, declaredCRC: 1, computedCRC: 2)), .part)
        XCTAssertFalse(t.isFinished)
        XCTAssertEqual(t.corruptFrame, .corruptFrame(typeByte: 0x25))
        XCTAssertTrue(t.endsOnQuiet)
        XCTAssertEqual(t.accept(.corruptFrame(typeByte: 0x2A, declaredCRC: 1, computedCRC: 2)), .unrelated)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(0)))),
                       .failed(.corruptFrame(typeByte: 0x25)))
        XCTAssertEqual(t.state, .failed(.corruptFrame(typeByte: 0x25)))
        XCTAssertEqual(t.acceptedCount, 2)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(typeByte: 0x25, payload: temperatureDay(2)))), .unrelated)
    }

    func testACorruptFirstTemperatureFrameLetsAQuietGapEndTheReply() {
        // Even when the very first frame is corrupt, a quiet gap may end the reply (as a failure, in the
        // sync engine), so a corrupt last frame cannot hold the wait open until the overall limit.
        var t = ReplyTracker(command: .v2(.temperature))
        XCTAssertFalse(t.endsOnQuiet)
        XCTAssertEqual(t.accept(.corruptFrame(typeByte: 0x25, declaredCRC: 1, computedCRC: 2)), .part)
        XCTAssertTrue(t.endsOnQuiet)
        XCTAssertEqual(t.corruptFrame, .corruptFrame(typeByte: 0x25))
        XCTAssertEqual(t.state, .waiting)
    }

    func testSleepAndSpO2StayOneFrame() throws {
        // Their reply is one frame (on the Mac and on the phone alike): it ends the reply whatever its days.
        var spo2 = ReplyTracker(command: .v2(.spo2))
        let yesterdayOnly = try BigDataFrame(typeByte: 0x2A, payload: [1] + [UInt8](repeating: 96, count: 48))
        XCTAssertEqual(spo2.accept(.frame(yesterdayOnly)), .complete)
        XCTAssertFalse(spo2.endsOnQuiet)
        var sleep = ReplyTracker(command: .v2(.sleep))
        XCTAssertEqual(sleep.accept(.frame(try BigDataFrame(typeByte: 0x27, payload: [1, 1, 4, 0, 0, 0, 0]))),
                       .complete)
        XCTAssertFalse(sleep.endsOnQuiet)
    }

    func testHoldsTodayReadsEveryDayBlock() {
        XCTAssertTrue(ReplyTracker.holdsToday([], blockLength: 50))
        XCTAssertTrue(ReplyTracker.holdsToday([0x00, 0x1E], blockLength: 50))
        XCTAssertFalse(ReplyTracker.holdsToday([0x02, 0x1E], blockLength: 50))
        XCTAssertFalse(ReplyTracker.holdsToday(temperatureDay(1), blockLength: 50))
        XCTAssertTrue(ReplyTracker.holdsToday(temperatureDay(1) + temperatureDay(0), blockLength: 50))
        XCTAssertFalse(ReplyTracker.holdsToday(temperatureDay(2) + temperatureDay(1), blockLength: 50))
        // A value byte of 0 is not a day block: only the block starts are read.
        XCTAssertFalse(ReplyTracker.holdsToday([0x01, 0x1E] + [UInt8](repeating: 0, count: 48), blockLength: 50))
        // Without a fixed block length only byte 0 is read.
        XCTAssertFalse(ReplyTracker.holdsToday([0x01, 0x00], blockLength: 0))
    }

    func testUARTTrackerIgnoresV2Events() throws {
        var t = ReplyTracker(command: .battery)
        XCTAssertEqual(t.accept(.frame(try BigDataFrame(validating: bytes("BC 2A 00 00 FF FF")))), .unrelated)
    }
}
