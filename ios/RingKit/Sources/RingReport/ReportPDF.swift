// RingReport: the report as a readable PDF (US Letter). Page 1: who and when, the wellness note, the
// summary table and how each number is made. Then one small daily chart per measure, then a table of
// every day. Source of truth: the doctor report plan (docs/IPHONE.md, "Report for your doctor").

public enum ReportPDF {
    static let margin = 50.0
    static let ink = PDFColor.gray(0.13)
    static let secondary = PDFColor.gray(0.42)
    static let rule = PDFColor.gray(0.82)
    static let band = PDFColor.gray(0.955)
    static let accent = PDFColor(0.12, 0.42, 0.36)
    static let noteFill = PDFColor(0.93, 0.96, 0.95)

    /// The PDF file of `report`.
    public static func bytes(_ report: DoctorReport) -> [UInt8] {
        let layout = Layout(report: report)
        layout.firstPage()
        layout.charts()
        layout.dayTable()
        layout.footers()
        return PDFDocument.bytes(pages: layout.pages, title: ReportWording.title + " " + layout.period)
    }

    /// The pages, drawn top to bottom with a cursor `y`; `ensure` starts a new page when the next block
    /// would not fit above the footer.
    final class Layout {
        let report: DoctorReport
        var pages: [PDFPage] = []
        var y = margin
        let width = 612.0 - 2 * margin
        let bottom = 792.0 - 56

        init(report: DoctorReport) {
            self.report = report
        }

        var period: String {
            ReportWording.periodLine(from: ReportFormat.date(report.window.firstDay),
                                     to: ReportFormat.date(report.window.lastDay), days: report.window.count)
        }

        func newPage() {
            pages.append(PDFPage())
            y = margin
        }

        func ensure(_ height: Double) {
            if pages.isEmpty || y + height > bottom { newPage() }
        }

        func draw(_ body: (inout PDFPage) -> Void) {
            body(&pages[pages.count - 1])
        }

        /// Wrapped text; returns nothing, moves the cursor below it.
        func paragraph(_ text: String, x: Double? = nil, maxWidth: Double? = nil, font: PDFFont = .regular,
                                size: Double, leading: Double? = nil, color: PDFColor = ink) {
            let x = x ?? margin
            let lines = PDFText.wrap(text, font: font, size: size, maxWidth: maxWidth ?? width)
            let lead = leading ?? size * 1.35
            for line in lines {
                ensure(lead)
                y += lead
                let yy = y - lead * 0.25
                draw { $0.text(line, x: x, y: yy, font: font, size: size, color: color) }
            }
        }

        func heading(_ text: String, size: Double = 13, spaceBefore: Double = 18) {
            ensure(spaceBefore + size * 2 + 40)
            y += spaceBefore + size
            let yy = y
            draw { $0.text(text, x: margin, y: yy, font: .bold, size: size, color: ink) }
            y += 8
        }

        // MARK: page 1

        func firstPage() {
            newPage()
            let made = ReportFormat.date(report.made.ringDay)
            y += 26
            var yy = y
            draw { $0.text(ReportWording.title, x: margin, y: yy, font: .bold, size: 24, color: ink) }
            y += 22
            yy = y
            let p = period
            draw { $0.text(p, x: margin, y: yy, font: .regular, size: 12.5, color: ink) }
            if let name = report.name {
                y += 18
                yy = y
                draw {
                    $0.text("Name:", x: margin, y: yy, font: .bold, size: 11.5, color: ink)
                    $0.text(name, x: margin + PDFText.width("Name: ", font: .bold, size: 11.5), y: yy,
                            font: .regular, size: 11.5, color: ink)
                }
            }
            y += 17
            yy = y
            let coverage = ReportWording.coverageLine(report.daysWithData, of: report.window.count)
            draw {
                $0.text(ReportWording.madeLine(made) + "  \u{00B7}  " + coverage, x: margin, y: yy, font: .regular,
                        size: 9.5, color: secondary)
            }
            y += 16
            noteBox()
            summaryTable()
            howMade()
        }

        func noteBox() {
            let size = 9.5, lead = 13.0, pad = 10.0
            let inner = width - 2 * pad - 4
            let lines = PDFText.wrap(ReportWording.wellnessNote, font: .bold, size: size, maxWidth: inner)
            let more = PDFText.wrap(ReportWording.purpose, font: .regular, size: size, maxWidth: inner)
            let h = Double(lines.count + more.count) * lead + 2 * pad + 4
            let top = y
            draw {
                $0.fill(x: margin, y: top, width: width, height: h, color: noteFill)
                $0.fill(x: margin, y: top, width: 3.5, height: h, color: accent)
            }
            var ly = top + pad + size
            for line in lines {
                let yy = ly
                draw { $0.text(line, x: margin + pad + 4, y: yy, font: .bold, size: size, color: ink) }
                ly += lead
            }
            ly += 4
            for line in more {
                let yy = ly
                draw { $0.text(line, x: margin + pad + 4, y: yy, font: .regular, size: size, color: ink) }
                ly += lead
            }
            y = top + h
        }

        /// Column left edges and widths of the summary table.
        static let columns: [(title: String, width: Double, right: Bool)] = [
            ("Measure", 124, false), ("Days", 38, true), ("Average", 92, true), ("Lowest", 84, true),
            ("Highest", 84, true), ("Change", 90, false),
        ]

        func summaryTable() {
            heading("Summary")
            let size = 9.5, headSize = 8.5
            let cols = Self.columns
            var x = margin
            var lefts: [Double] = []
            for c in cols { lefts.append(x); x += c.width }
            let gap = 8.0
            // Header row.
            y += headSize + 4
            let hy = y
            draw {
                for (i, c) in cols.enumerated() {
                    if c.right {
                        $0.textRight(c.title.uppercased(), right: lefts[i] + c.width - 2, y: hy, font: .bold,
                                     size: headSize, color: secondary)
                    } else {
                        $0.text(c.title.uppercased(), x: lefts[i] + (i == cols.count - 1 ? gap : 2), y: hy,
                                font: .bold, size: headSize, color: secondary)
                    }
                }
            }
            y += 6
            let ry = y
            draw { $0.line([(margin, ry), (margin + width, ry)], width: 0.8, color: rule) }
            for (row, s) in report.summaries.enumerated() {
                let change = PDFText.wrap(s.change.text(s.metric), font: .regular, size: size - 0.5,
                                          maxWidth: cols[5].width - gap - 2)
                let rowHeight = max(24, Double(change.count) * 11.5 + 10)
                ensure(rowHeight)
                let top = y
                if row % 2 == 1 {
                    draw { $0.fill(x: margin, y: top, width: width, height: rowHeight, color: band) }
                }
                let base = top + 15.5
                let values: [String] = [
                    "\(s.daysWithData)",
                    s.average.map { ReportFormat.value($0, s.metric) } ?? "-",
                    s.lowest.map { ReportFormat.value($0, s.metric) } ?? "-",
                    s.highest.map { ReportFormat.value($0, s.metric) } ?? "-",
                ]
                draw {
                    $0.text(s.metric.title, x: lefts[0] + 2, y: base, font: .bold, size: size, color: ink)
                    for (i, v) in values.enumerated() {
                        let c = cols[i + 1]
                        let fit = Layout.fitted(v, maxWidth: c.width - 4, size: size)
                        $0.textRight(v, right: lefts[i + 1] + c.width - 2, y: base, font: .regular, size: fit,
                                     color: i == 0 ? secondary : ink)
                    }
                    for (i, line) in change.enumerated() {
                        $0.text(line, x: lefts[5] + gap, y: base + Double(i) * 11.5, font: .regular,
                                size: size - 0.5, color: ink)
                    }
                }
                y = top + rowHeight
            }
            let ly = y
            draw { $0.line([(margin, ly), (margin + width, ly)], width: 0.8, color: rule) }
            y += 6
            if let t = report.sleepTimes {
                paragraph(ReportWording.sleepTimesLine(bedtime: ReportFormat.clock(minuteOfDay: t.bedtime),
                                                       wake: ReportFormat.clock(minuteOfDay: t.wakeTime),
                                                       nights: t.nights), size: 9.5)
            }
            y += 2
            paragraph(ReportWording.halvesNote, size: 8.5, color: secondary)
        }

        /// The font size at which `text` fits `maxWidth` (at most `size`, at least 7).
        static func fitted(_ text: String, maxWidth: Double, size: Double) -> Double {
            let w = PDFText.width(text, font: .regular, size: size)
            return w <= maxWidth ? size : max(7, size * maxWidth / w)
        }

        func howMade() {
            heading("How these numbers are made")
            for m in ReportMetric.allCases {
                let lines = PDFText.wrap(m.howMade, font: .regular, size: 9, maxWidth: width - 130)
                let h = Double(lines.count) * 12 + 6
                ensure(h)
                let top = y
                draw {
                    $0.text(m.title, x: margin, y: top + 10, font: .bold, size: 9, color: ink)
                    for (i, line) in lines.enumerated() {
                        $0.text(line, x: margin + 130, y: top + 10 + Double(i) * 12, font: .regular, size: 9,
                                color: ink)
                    }
                }
                y = top + h
            }
            y += 4
            paragraph(ReportWording.fhirNote, size: 8.5, color: secondary)
        }

        // MARK: charts

        func charts() {
            newPage()
            heading("Day by day", size: 16, spaceBefore: 6)
            y += 2
            for m in ReportMetric.allCases { chart(m) }
        }

        /// A short value for the chart's axis labels.
        static func axisLabel(_ x: Double, _ m: ReportMetric) -> String {
            switch m {
            case .sleep: return ReportFormat.duration(minutes: Int(x.rounded(.toNearestOrAwayFromZero)))
            case .skinTemp: return ReportFormat.number(x, decimals: 1) + " \u{00B0}C"
            case .spo2: return ReportFormat.number(x, decimals: 0) + "%"
            case .steps: return ReportFormat.grouped(Int(x.rounded(.toNearestOrAwayFromZero)))
            default: return ReportFormat.number(x, decimals: 0) + " " + m.unit
            }
        }

        func chart(_ m: ReportMetric) {
            let plotHeight = 62.0, labelWidth = 58.0
            ensure(plotHeight + 46)
            let s = report.summary(m)
            let titleY = y + 12
            let right = margin + width
            draw {
                $0.text(m.title, x: margin, y: titleY, font: .bold, size: 10, color: ink)
                if let avg = s.average {
                    $0.textRight("Average " + ReportFormat.value(avg, m), right: right, y: titleY, font: .regular,
                                 size: 9, color: secondary)
                }
            }
            let top = y + 22, left = margin + labelWidth
            let plotWidth = right - left
            let days = report.days
            let values = days.map { $0.value(m) }
            let present = values.compactMap { $0 }
            draw {
                $0.line([(left, top), (right, top)], width: 0.5, color: rule)
                $0.line([(left, top + plotHeight), (right, top + plotHeight)], width: 0.5, color: rule)
            }
            if let lo = present.min(), let hi = present.max() {
                let span = hi - lo
                let pad = span == 0 ? max(abs(hi) * 0.05, 1) : span * 0.12
                let yMin = lo - pad, yMax = hi + pad
                func py(_ v: Double) -> Double { top + plotHeight - (v - yMin) / (yMax - yMin) * plotHeight }
                func px(_ i: Int) -> Double {
                    days.count <= 1 ? left + plotWidth / 2 : left + 4 + Double(i) / Double(days.count - 1) * (plotWidth - 8)
                }
                draw {
                    $0.textRight(Layout.axisLabel(hi, m), right: left - 6, y: py(hi) + 3, font: .regular, size: 7.5,
                                 color: secondary)
                    if hi != lo {
                        $0.textRight(Layout.axisLabel(lo, m), right: left - 6, y: py(lo) + 3, font: .regular,
                                     size: 7.5, color: secondary)
                    }
                    if let avg = s.average {
                        $0.line([(left, py(avg)), (right, py(avg))], width: 0.6, color: secondary, dashed: true)
                    }
                }
                // The line, broken at days without a value; single days and short windows as dots.
                var run: [(Double, Double)] = []
                func flush(_ page: inout PDFPage) {
                    if run.count >= 2 { page.line(run, width: 1.3, color: accent) }
                    if run.count == 1 { page.dot(x: run[0].0, y: run[0].1, radius: 1.8, color: accent) }
                    run = []
                }
                draw {
                    for (i, v) in values.enumerated() {
                        if let v { run.append((px(i), py(v))) } else { flush(&$0) }
                    }
                    flush(&$0)
                    if days.count <= 31 {
                        for (i, v) in values.enumerated() {
                            if let v { $0.dot(x: px(i), y: py(v), radius: 1.6, color: accent) }
                        }
                    }
                }
                // Date labels: first, middle and last day.
                let labelY = top + plotHeight + 11
                let mid = days.count / 2
                draw {
                    $0.text(ReportFormat.shortDate(days[0].date), x: left, y: labelY, font: .regular, size: 7.5,
                            color: secondary)
                    let midText = ReportFormat.shortDate(days[mid].date)
                    $0.text(midText, x: px(mid) - PDFText.width(midText, font: .regular, size: 7.5) / 2, y: labelY,
                            font: .regular, size: 7.5, color: secondary)
                    $0.textRight(ReportFormat.shortDate(days[days.count - 1].date), right: right, y: labelY,
                                 font: .regular, size: 7.5, color: secondary)
                }
            } else {
                draw {
                    $0.text("No readings in this period", x: left + 8, y: top + plotHeight / 2 + 3, font: .regular,
                            size: 9, color: secondary)
                }
            }
            y = top + plotHeight + 24
        }

        // MARK: table of days

        static let dayColumns: [(title: String, width: Double)] = [
            ("Date", 78), ("Sleep record", 74), ("Bedtime", 52), ("Wake", 46), ("Lowest HR", 56),
            ("HRV", 44), ("SpO2", 40), ("Skin temp", 58), ("Steps", 64),
        ]

        func dayTable() {
            newPage()
            heading("Every day", size: 16, spaceBefore: 6)
            tableHeader()
            for (i, d) in report.days.reversed().enumerated() {
                if y + 14 > bottom {
                    newPage()
                    heading("Every day (continued)", size: 12, spaceBefore: 6)
                    tableHeader()
                }
                let top = y
                if i % 2 == 1 { draw { $0.fill(x: margin, y: top, width: width, height: 14, color: band) } }
                let cells: [String] = [
                    ReportFormat.date(d.date),
                    d.night.map { ReportFormat.duration(minutes: $0.minutes) } ?? "-",
                    d.night.map { ReportFormat.clock(minuteOfDay: $0.start.minuteOfDay) } ?? "-",
                    d.night.map { ReportFormat.clock(minuteOfDay: $0.end.minuteOfDay) } ?? "-",
                    d.restingHR.map { ReportFormat.number($0, decimals: 0) } ?? "-",
                    d.hrv.map { ReportFormat.number($0, decimals: 0) } ?? "-",
                    d.spo2.map { ReportFormat.number($0, decimals: 0) } ?? "-",
                    d.skinTempC.map { ReportFormat.number($0, decimals: 1) } ?? "-",
                    d.steps.map { ReportFormat.grouped($0) } ?? "-",
                ]
                let color = d.hasData ? ink : secondary
                draw {
                    var x = margin
                    for (c, cell) in cells.enumerated() {
                        let col = Self.dayColumns[c]
                        if c == 0 {
                            $0.text(cell, x: x + 2, y: top + 10, font: .regular, size: 8.5, color: color)
                        } else {
                            $0.textRight(cell, right: x + col.width - 4, y: top + 10, font: .regular, size: 8.5,
                                         color: color)
                        }
                        x += col.width
                    }
                }
                y = top + 14
            }
            y += 6
            paragraph("Newest day first. Units: resting heart rate (night) in bpm, HRV in ms, SpO2 in %, skin "
                      + "temperature in \u{00B0}C. A dash means no reading that day.", size: 8, color: secondary)
        }

        func tableHeader() {
            let top = y
            draw {
                var x = margin
                for (c, col) in Self.dayColumns.enumerated() {
                    if c == 0 {
                        $0.text(col.title.uppercased(), x: x + 2, y: top + 10, font: .bold, size: 7.5, color: secondary)
                    } else {
                        $0.textRight(col.title.uppercased(), right: x + col.width - 4, y: top + 10, font: .bold,
                                     size: 7.5, color: secondary)
                    }
                    x += col.width
                }
                $0.line([(margin, top + 15), (margin + width, top + 15)], width: 0.8, color: rule)
            }
            y = top + 18
        }

        // MARK: footers

        /// The footer: a rule, then two lines whose baselines stay 26 pt or more above the page's edge, clear of
        /// the unprintable band (about 0.25 in) of many home printers. The content ends at `bottom`, above the rule.
        func footers() {
            let total = pages.count
            let left = ReportWording.title + (report.name.map { " for " + $0 } ?? "") + "  \u{00B7}  " + period
            for i in pages.indices {
                pages[i].line([(margin, 744.0), (612.0 - margin, 744.0)], width: 0.5, color: rule)
                pages[i].text(left, x: margin, y: 792 - 36, font: .regular, size: 7.5, color: secondary)
                pages[i].textRight("Page \(i + 1) of \(total)", right: 612 - margin, y: 792 - 36, font: .regular,
                                   size: 7.5, color: secondary)
                pages[i].text(ReportWording.footerNote, x: margin, y: 792 - 26, font: .regular, size: 7.5,
                              color: secondary)
            }
        }
    }
}
