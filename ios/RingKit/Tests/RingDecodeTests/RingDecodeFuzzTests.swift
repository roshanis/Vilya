// RingDecodeTests: random, truncated and sliced inputs never trap, and results keep their shape.
// Seeded, so a failure always reproduces.
import Foundation
import RingTime
import XCTest
@testable import RingDecode

/// SplitMix64: a small seeded generator, the same sequence on every platform.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class RingDecodeFuzzTests: XCTestCase {
    let edgeDays: [RingDay] = [
        RingDay(year: 1, month: 1, day: 1)!, RingDay(year: 1, month: 1, day: 2)!,
        RingDay(year: 9999, month: 12, day: 31)!, RingDay(year: 9999, month: 12, day: 30)!,
        RingDay(year: 2030, month: 1, day: 15)!,
    ]

    func randomBytes(_ rng: inout SeededGenerator, maxCount: Int) -> Data {
        let count = Int.random(in: 0...maxCount, using: &rng)
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &rng) })
    }

    /// Mostly a ring-like first byte, so the decoders get past their first check.
    func packet(_ rng: inout SeededGenerator, command: UInt8) -> Data {
        var bytes = [UInt8](randomBytes(&rng, maxCount: 20))
        if !bytes.isEmpty, Bool.random(using: &rng) { bytes[0] = command }
        if bytes.count > 1, Int.random(in: 0..<4, using: &rng) == 0 {
            bytes[1] = [0x00, 0x01, 0x02, 0xF0, 0xFF].randomElement(using: &rng)!
        }
        return Data(bytes)
    }

    func frame(_ rng: inout SeededGenerator, type: UInt8) -> Data {
        var bytes = [UInt8](randomBytes(&rng, maxCount: 300))
        if bytes.count > 1, Int.random(in: 0..<4, using: &rng) != 0 { bytes[1] = type }
        if bytes.count > 3, Bool.random(using: &rng) {  // a length that fits, or nearly
            let n = max(0, bytes.count - 6 + Int.random(in: -3...3, using: &rng))
            bytes[2] = UInt8(n & 0xFF)
            bytes[3] = UInt8((n >> 8) & 0xFF)
        }
        return Data(bytes)
    }

    func randomDay(_ rng: inout SeededGenerator) -> RingDay {
        if Int.random(in: 0..<4, using: &rng) == 0 { return edgeDays.randomElement(using: &rng)! }
        return RingDay(daysSince1970: Int.random(in: -719_162...2_932_896, using: &rng))!
    }

    func assertOrdered<T>(_ rows: [T], _ time: (T) -> WallMinute, strictly: Bool = true, file: StaticString = #filePath,
                          line: UInt = #line) {
        for (a, b) in zip(rows, rows.dropFirst()) {
            let ok = strictly ? time(a) < time(b) : time(a) <= time(b)
            XCTAssertTrue(ok, "out of order: \(time(a)) then \(time(b))", file: file, line: line)
        }
    }

    func testRandomInputsNeverTrap() {
        var rng = SeededGenerator(seed: 7)
        for _ in 0..<3000 {
            let day = randomDay(&rng)
            let count = Int.random(in: 0...8, using: &rng)

            let steps = RingDecoder.steps((0..<count).map { _ in packet(&rng, command: 0x43) })
            assertOrdered(steps, \.start)
            for row in steps { XCTAssertEqual(row.start.minuteOfDay % 15, 0) }

            typealias Series = ([Data], RingDay) -> [TimedValue]
            let series: [(UInt8, Series)] = [
                (0x15, { RingDecoder.hrLog($0, day: $1) }),
                (0x37, { RingDecoder.stress($0, day: $1) }),
                (0x39, { RingDecoder.hrv($0, day: $1) }),
            ]
            for (command, decode) in series {
                let rows = decode((0..<count).map { _ in packet(&rng, command: command) }, day)
                assertOrdered(rows, \.time)
                for row in rows {
                    XCTAssertEqual(row.time.ringDay, day)
                    XCTAssertTrue((1...254).contains(row.value))
                }
            }

            let spo2 = RingDecoder.spo2(frame(&rng, type: 0x2A), now: day)
            assertOrdered(spo2, \.time)
            for row in spo2 { XCTAssertTrue(row.time <= day.midnight.adding(minutes: 1439)! && (1...255).contains(row.value)) }

            let temperature = RingDecoder.temperature(frame(&rng, type: 0x25), now: day)
            assertOrdered(temperature, \.time)
            for row in temperature { XCTAssertTrue(row.celsius >= 20.1 && row.celsius <= 45.5) }

            let sleep = RingDecoder.sleep(frame(&rng, type: 0x27), now: day)
            assertOrdered(sleep, \.start, strictly: false)
            for session in sleep {
                for stage in session.stages { XCTAssertGreaterThan(stage.minutes, 0) }
                assertOrdered(session.stages, \.start)
            }

            let chunks = (0..<count).map { _ in frame(&rng, type: 0x27) }
            let joined = chunks.reduce(Data(), +)
            var used = 0
            for f in RingDecoder.reassembleBigData(chunks) {
                XCTAssertEqual(f.first, 0xBC)
                XCTAssertGreaterThanOrEqual(f.count, 6)
                used += f.count
            }
            XCTAssertLessThanOrEqual(used, joined.count)

            _ = try? RingDecoder.pref(packet(&rng, command: [0x16, 0x2C, 0x36, 0x38, 0x3A].randomElement(using: &rng)!))
        }
    }

    /// Synthetic valid frames covering every decoder so truncation and non-zero Data slices are tested
    /// directly in Swift without external JSON files.
    private func syntheticSampleInputs() -> (day: RingDay, steps: [Data], hr: [Data], stress: [Data], hrv: [Data],
                                             spo2: Data, temp: Data, sleep: Data, pref: Data, bigChunks: [Data]) {
        let day = RingDay(iso: "2026-06-15")!
        // Steps detail packet (0x43): BCD date 26-06-15, slot 36 (09:00), 120 steps, 85 m, 4200 small cal
        let stepsPkt = Data([0x43, 0x26, 0x06, 0x15, 0x24, 0x00, 0x01, 0x78, 0x00, 0x55, 0x00, 0x68, 0x10, 0x00, 0x00, 0x00])
        // HR log header (0x15, sub 0x00) + data packet (sub 0x02)
        let hrHdr = Data([0x15, 0x00, 0x02, 0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let hrData = Data([0x15, 0x02, 0x3C, 0x3E, 0x40, 0x42, 0x3B, 0x3D, 0x3F, 0x41, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        // Stress packets (0x37)
        let stressHdr = Data([0x37, 0x00, 0x02, 0x1E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let stressData = Data([0x37, 0x01, 0x18, 0x1A, 0x20, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        // HRV packets (0x39)
        let hrvHdr = Data([0x39, 0x00, 0x02, 0x1E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let hrvData = Data([0x39, 0x01, 0x2D, 0x32, 0x30, 0x2E, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        // V2 BigData SpO2 frame (0xBC 0x2A): 1 day (daysAgo=0), 48 bytes (24 hours min/max)
        var spo2Payload = Data([0x00])
        for h in 0..<24 { spo2Payload.append(contentsOf: h < 6 ? [97, 99] : [0, 0]) }
        let spo2 = Data([0xBC, 0x2A, UInt8(spo2Payload.count & 0xFF), UInt8(spo2Payload.count >> 8), 0x00, 0x00]) + spo2Payload
        // V2 BigData Temperature frame (0xBC 0x25): daysAgo=0, count=2, raw 3650 (36.50 C) at 00:30, 3660 at 01:00
        let tempPayload = Data([0x00, 0x02, 0x1E, 0x00, 0x42, 0x0E, 0x3C, 0x00, 0x4C, 0x0E])
        let temp = Data([0xBC, 0x25, UInt8(tempPayload.count & 0xFF), UInt8(tempPayload.count >> 8), 0x00, 0x00]) + tempPayload
        // V2 BigData Sleep frame (0xBC 0x27): 1 day, daysAgo=0, start=23:00 (1380 -> 0x64 0x05), end=06:30 (390 -> 0x86 0x01), 3 stages
        let sleepDay = Data([0x00, 0x0A, 0x64, 0x05, 0x86, 0x01, 0x02, 0x78, 0x03, 0x5A, 0x04, 0x46])
        let sleepPayload = Data([0x01, 0x00]) + sleepDay
        let sleep = Data([0xBC, 0x27, UInt8(sleepPayload.count & 0xFF), UInt8(sleepPayload.count >> 8), 0x00, 0x00]) + sleepPayload
        // Pref packet (0x16): HR interval enabled, 15 min
        let pref = Data([0x16, 0x01, 0x01, 0x0F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let bigChunks = [spo2.prefix(20), spo2.dropFirst(20)]
        return (day, [stepsPkt], [hrHdr, hrData], [stressHdr, stressData], [hrvHdr, hrvData],
                spo2, temp, sleep, pref, bigChunks.map(Data.init))
    }

    /// Every prefix of every synthetic sample input: a cut-off reply never traps.
    func testTruncatedSyntheticInputsNeverTrap() {
        let s = syntheticSampleInputs()
        let inputs: [Data] = s.steps + s.hr + s.stress + s.hrv + [s.spo2, s.temp, s.sleep, s.pref]
        var calls = 0
        for input in inputs {
            for n in 0...input.count {
                let cut = input.prefix(n)
                _ = RingDecoder.steps([cut])
                _ = RingDecoder.hrLog([cut], day: s.day)
                _ = RingDecoder.stress([cut, cut], day: s.day)
                _ = RingDecoder.hrv([cut], day: s.day)
                _ = RingDecoder.reassembleBigData([cut, cut])
                _ = RingDecoder.spo2(cut, now: s.day)
                _ = RingDecoder.temperature(cut, now: s.day)
                _ = RingDecoder.sleep(cut, now: s.day)
                _ = try? RingDecoder.pref(cut)
                calls += 1
            }
        }
        XCTAssertGreaterThan(calls, 100)
    }

    /// A `Data` slice does not start at index 0; the decoders must read it from its own start.
    func testDataSlicesDecodeLikeCopies() throws {
        func sliced(_ data: Data) -> Data {
            let buffer = Data([0xBC, 0x43, 0x15]) + data + Data([0xBC, 0x2A, 0xFF])
            return buffer[3..<(3 + data.count)]
        }
        let s = syntheticSampleInputs()
        XCTAssertEqual(RingDecoder.steps(s.steps.map(sliced)), RingDecoder.steps(s.steps))
        XCTAssertEqual(RingDecoder.hrLog(s.hr.map(sliced), day: s.day), RingDecoder.hrLog(s.hr, day: s.day))
        XCTAssertEqual(RingDecoder.stress(s.stress.map(sliced), day: s.day), RingDecoder.stress(s.stress, day: s.day))
        XCTAssertEqual(RingDecoder.hrv(s.hrv.map(sliced), day: s.day), RingDecoder.hrv(s.hrv, day: s.day))
        XCTAssertEqual(RingDecoder.reassembleBigData(s.bigChunks.map(sliced)), RingDecoder.reassembleBigData(s.bigChunks))
        XCTAssertEqual(RingDecoder.spo2(sliced(s.spo2), now: s.day), RingDecoder.spo2(s.spo2, now: s.day))
        XCTAssertEqual(RingDecoder.temperature(sliced(s.temp), now: s.day), RingDecoder.temperature(s.temp, now: s.day))
        XCTAssertEqual(RingDecoder.sleep(sliced(s.sleep), now: s.day), RingDecoder.sleep(s.sleep, now: s.day))
        XCTAssertEqual(try RingDecoder.pref(sliced(s.pref)), try RingDecoder.pref(s.pref))
    }

    /// The largest lengths and the first and last days: no arithmetic overflow.
    func testExtremeLengthsAndDays() {
        var big = Data([0xBC, 0x27, 0xFF, 0xFF, 0, 0])
        big.append(Data(repeating: 0xFF, count: 0xFFFF))
        for day in edgeDays {
            XCTAssertEqual(RingDecoder.reassembleBigData([big]).count, 1)
            XCTAssertEqual(RingDecoder.reassembleBigData([big.dropLast()]).count, 0)
            _ = RingDecoder.sleep(big, now: day)
            _ = RingDecoder.spo2(Data([0xBC, 0x2A, 0xFF, 0xFF, 0, 0]) + Data(repeating: 0xFF, count: 0xFFFF), now: day)
            _ = RingDecoder.temperature(Data([0xBC, 0x25, 0xFF, 0xFF, 0, 0]) + Data(repeating: 0xFF, count: 0xFFFF), now: day)
            let series = (0...255).map { Data([0x15, UInt8($0)] + [UInt8](repeating: 0xFE, count: 14)) }
            XCTAssertTrue(RingDecoder.hrLog(series, day: day).isEmpty)  // sub 0xFF voids HR
            XCTAssertFalse(RingDecoder.stress(series.map { Data([UInt8(0x37)] + [UInt8]($0.dropFirst())) }, day: day).isEmpty)
        }
        XCTAssertTrue(RingDecoder.steps([]).isEmpty)
        XCTAssertTrue(RingDecoder.reassembleBigData([]).isEmpty)
        XCTAssertThrowsError(try RingDecoder.pref(Data()))
    }

    /// A session one day before 0001-01-01 is skipped; stages past 9999-12-31 23:59 are cut.
    func testCalendarEdges() {
        let first = RingDay(year: 1, month: 1, day: 1)!
        // start 10 > end 0 on the first day: the start would fall on day 0000-12-31.
        let before = Data([0xBC, 0x27, 7, 0, 0, 0, 1, 0, 4, 10, 0, 0, 0])
        XCTAssertTrue(RingDecoder.sleep(before, now: first).isEmpty)

        let last = RingDay(year: 9999, month: 12, day: 31)!
        // 23:00 to 23:30 with stages of 255 minutes: the second stage would start in year 10000, so it is cut.
        var payload: [UInt8] = [1, 0, 8, 0x64, 0x05, 0x82, 0x05, 2, 0xFF, 3, 0xFF]
        let frame = Data([0xBC, 0x27, UInt8(payload.count), 0, 0, 0] + payload)
        let sessions = RingDecoder.sleep(frame, now: last)
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions.first?.stages.count, 1)
        XCTAssertEqual(sessions.first?.stages.first?.start.iso, "9999-12-31T23:00")
        payload[0] = 0
        XCTAssertTrue(RingDecoder.sleep(Data([0xBC, 0x27, UInt8(payload.count), 0, 0, 0] + payload), now: last).isEmpty)
    }
}
