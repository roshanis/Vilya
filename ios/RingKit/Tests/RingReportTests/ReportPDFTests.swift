// RingReportTests: the PDF writer and the report's PDF. The file's structure (objects, cross-reference
// offsets, page count), the text it holds, the encoding and the same bytes for the same report.
// Synthetic data only. With REPORT_SAMPLE_DIR set, the sample PDFs are also written there.
import Foundation
import XCTest
import RingReport
import RingTime

final class ReportPDFTests: XCTestCase {
    private func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

    /// Latin-1 view of the bytes, so every byte is one character and offsets match.
    private func latin1(_ bytes: [UInt8]) -> String { String(bytes.map { Character(Unicode.Scalar($0)) }) }

    func testFileStructureIsConsistent() throws {
        let report = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days90)
        let bytes = ReportPDF.bytes(report)
        let s = latin1(bytes)
        XCTAssertTrue(s.hasPrefix("%PDF-1.4\n"))
        XCTAssertTrue(s.hasSuffix("%%EOF\n"))
        // startxref points at "xref", and each entry at its "N 0 obj".
        let tail = s.components(separatedBy: "startxref\n").last!
        let xref = try XCTUnwrap(Int(tail.split(separator: "\n")[0]))
        let chars = Array(s)
        XCTAssertEqual(String(chars[xref..<xref + 4]), "xref")
        let table = s[s.index(s.startIndex, offsetBy: xref)...].split(separator: "\n")
        let count = try XCTUnwrap(Int(table[1].split(separator: " ")[1]))
        for n in 1..<count {
            let offset = try XCTUnwrap(Int(table[2 + n].prefix(10)))
            let head = "\(n) 0 obj"
            XCTAssertEqual(String(chars[offset..<offset + head.count]), head)
        }
        // Each stream's /Length is its byte count.
        let streams = try NSRegularExpression(pattern: "/Length (\\d+) >>\nstream\n")
        for m in streams.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) {
            let length = Int((s as NSString).substring(with: m.range(at: 1)))!
            let start = m.range.location + m.range.length
            XCTAssertEqual(String(chars[(start + length)..<(start + length + 9)]), "endstream")
        }
        // Page count: page 1, at least one page of charts, and the 90 days' table on two pages.
        let pages = try XCTUnwrap(Int(s.components(separatedBy: "/Count ")[1].prefix { $0.isNumber }))
        XCTAssertGreaterThanOrEqual(pages, 4)
        XCTAssertEqual(s.components(separatedBy: "/Type /Page ").count - 1, pages)
        XCTAssertTrue(s.contains("Page \(pages) of \(pages)"))
        XCTAssertEqual(bytes, ReportPDF.bytes(report))   // same report, same bytes
    }

    func testTheReportsTextIsInIt() {
        let report = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days30)
        let s = latin1(ReportPDF.bytes(report))
        for t in ["(Ring report) Tj", "(Name:) Tj", "(Sample Person) Tj", "(Summary) Tj", "(Day by day) Tj",
                  "(Every day) Tj", "(How these numbers are made) Tj", "(Resting heart rate \\(night\\)) Tj",
                  "(24 Oct 2026 to 22 Nov 2026 \\(30 days\\)) Tj", "(22 Nov 2026) Tj"] {
            XCTAssertTrue(s.contains(t), t)
        }
        XCTAssertTrue(s.contains("not a medical device"))
        XCTAssertTrue(s.contains("\u{00B0}C"))      // the degree sign as one WinAnsi byte
        XCTAssertTrue(s.contains("/Title (Ring report 24 Oct 2026 to 22 Nov 2026 \\(30 days\\))"))
        // No name typed: no name line.
        let anonymous = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: .days30, name: nil)
        XCTAssertFalse(latin1(ReportPDF.bytes(anonymous)).contains("(Name:) Tj"))
    }

    func testAnEmptyReportStillMakesAFile() {
        let d = RingDay(iso: "2026-11-22")!
        let report = DoctorReport(window: ReportWindow(lastDay: d, length: .days30), made: d.midnight, name: nil, days: [])
        let s = latin1(ReportPDF.bytes(report))
        XCTAssertTrue(s.contains("(No readings in this period) Tj"))
        XCTAssertTrue(s.contains("(Days with data: 0 of 30)") || s.contains("Days with data: 0 of 30"))
    }

    func testWinAnsiEscapingAndWidths() {
        XCTAssertEqual(PDFText.winAnsi("A\u{00B0}\u{00E9}\u{2013}\u{0D30}\u{1F600}"), [0x41, 0xB0, 0xE9, 0x96, 0x3F, 0x3F])
        XCTAssertEqual(PDFText.winAnsi("\n"), [0x3F])
        XCTAssertEqual(PDFText.escaped(Array("a(b)\\c".utf8)), Array("a\\(b\\)\\\\c".utf8))
        XCTAssertEqual(PDFText.width("Hello", font: .regular, size: 10), 22.78, accuracy: 1e-9)   // 722+556+222+222+556
        XCTAssertEqual(PDFText.width("Hello", font: .bold, size: 10), 24.45, accuracy: 1e-9)      // 722+556+278+278+611
    }

    func testWrapKeepsLinesWithinTheWidth() {
        let text = ReportWording.wellnessNote
        let lines = PDFText.wrap(text, font: .regular, size: 9.5, maxWidth: 200)
        XCTAssertGreaterThan(lines.count, 2)
        XCTAssertEqual(lines.joined(separator: " "), text)
        for line in lines { XCTAssertLessThanOrEqual(PDFText.width(line, font: .regular, size: 9.5), 200) }
        XCTAssertEqual(PDFText.wrap("a\nb", font: .regular, size: 9, maxWidth: 100), ["a", "b"])
        XCTAssertEqual(PDFText.wrap("Supercalifragilistic", font: .regular, size: 9, maxWidth: 10), ["Supercalifragilistic"])
    }

    func testWritesSamplePDFsWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["REPORT_SAMPLE_DIR"] else { return }
        for length in ReportLength.allCases {
            let r = ReportSample.report(lastDay: RingDay(iso: "2026-11-22")!, length: length)
            try Data(ReportPDF.bytes(r)).write(to: URL(fileURLWithPath: "\(dir)/sample-\(length.rawValue).pdf"))
        }
        let d = RingDay(iso: "2026-11-22")!
        let empty = DoctorReport(window: ReportWindow(lastDay: d, length: .days30), made: d.midnight, name: nil, days: [])
        try Data(ReportPDF.bytes(empty)).write(to: URL(fileURLWithPath: "\(dir)/sample-empty.pdf"))
    }
}
