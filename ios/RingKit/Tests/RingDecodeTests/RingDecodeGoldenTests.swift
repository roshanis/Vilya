// RingDecodeTests: the Swift decoders give exactly parsers.py's outputs on every golden case.
// Golden files: tools/make_decode_golden.py (tests/vectors, DECODER-NOTES, sweeps, seeded random inputs).
import Foundation
import XCTest
@testable import RingDecode

final class RingDecodeGoldenTests: XCTestCase {
    /// Checks every case of one file and returns how many ran.
    @discardableResult
    func check(_ file: String, minimum: Int) throws -> Int {
        let cases = try Golden.load(file)
        XCTAssertGreaterThanOrEqual(cases.count, minimum, "\(file): too few cases")
        var failures = 0
        for c in cases {
            guard let got = Golden.run(c) else {
                XCTFail("\(file)/\(c.name): unreadable arguments or unknown function \(c.func_)")
                continue
            }
            if got != c.expect {
                failures += 1
                if failures <= 20 {
                    XCTFail("\(file)/\(c.name) (\(c.func_)):\n expected \(JSONValue.object(c.expect))\n got      \(JSONValue.object(got))")
                }
            }
        }
        XCTAssertEqual(failures, 0, "\(file): \(failures) of \(cases.count) cases differ from parsers.py")
        return cases.count
    }

    func testStoredVectors() throws {
        let count = try check("vectors.json", minimum: 66)
        XCTAssertEqual(count, 66)
    }

    func testDecoderNotes() throws {
        let cases = try Golden.load("decoder_notes.json")
        // Every one of the 41 rows contributes at least one call.
        let rows = Set(cases.map { $0.name.prefix(6) })
        XCTAssertEqual(rows.count, 41)
        try check("decoder_notes.json", minimum: 41)
    }

    func testSweeps() throws {
        try check("extras.json", minimum: 300)
    }

    func testSeededRandomInputs() throws {
        try check("random.json", minimum: 1000)
    }

    func testEveryFunctionIsCovered() throws {
        var funcs = Set<String>()
        for file in ["vectors.json", "decoder_notes.json", "extras.json", "random.json"] {
            funcs.formUnion(try Golden.load(file).map(\.func_))
        }
        XCTAssertEqual(funcs, ["parse_steps", "parse_hr_log", "parse_stress", "parse_hrv", "reassemble_bigdata",
                               "parse_spo2", "parse_temperature", "parse_sleep", "parse_pref"])
    }
}
