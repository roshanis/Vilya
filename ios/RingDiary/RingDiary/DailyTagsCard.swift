import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI


// MARK: - Daily tags

/// day-tags.json, next to ring.db in Library/Application Support/Ring: the folder is made as ring.db's
/// is, protected until the phone is first unlocked after a restart.
enum DayTagStore {
    static func url() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("Ring", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir.appendingPathComponent(DayTagFile.name)
    }

    static func read() -> DayTagFile.Contents {
        guard let file = try? url() else { return .unreadable }
        return DayTagFile.read(file)
    }
}

/// The Daily tags card (docs/SCORES.md "Daily tags"): the tags for `day`, then each tag with enough nights
/// next to the other nights, or, before any has enough, how far along it is. The tags are read from
/// day-tags.json when the card appears (not with `readsFile` false: sample mode) and written after each tap.
/// With `saves` false (sample mode, and the dimmed copy of the previous day) a tap changes the screen only.
struct DailyTagsCard: View {
    /// The day the taps go to (`TagComparison.tagDay`): the page's day, or yesterday on today's page
    /// before the wake-up time, when `note` says so.
    let day: String
    let note: String?
    /// The day the card's clock is on (not the day the day list was last read on), and whether last night is
    /// in at that moment: which nights are compared.
    let today: String
    let lastNightIn: Bool
    /// The trend days (the last 30 days with data): the nights compared.
    let trends: [TrendDay]
    let saves: Bool
    let readsFile: Bool
    /// Nil until the file is read.
    @State private var contents: DayTagFile.Contents? = nil
    @State private var saveFailed = false
    /// The tag log immediately before the last edit on this day, for one-tap undo.
    @State private var undoLog: DayTagLog? = nil

    var body: some View {
        DashCard(title: "Daily tags") {
            if let contents, let log = contents.shownLog {
                VStack(alignment: .leading, spacing: Space.m) {
                    if contents.isDamaged {
                        ChartCaption(TagComparison.damagedNotice)
                    }
                    ChartCaption(TagComparison.prompt(day: day))
                    if let note {
                        ChartCaption(note)
                    }
                    TagFlow(spacing: Space.s) {
                        ForEach(TagKind.allCases, id: \.self) { tag in
                            TagButton(label: tag.label, symbol: tag.symbol, isOn: log.tags(on: day).contains(tag)) {
                                change { $0.toggle(tag, on: day) }
                            }
                        }
                        TagButton(label: DayTagLog.nothingLabel, symbol: "minus.circle", isOn: log.isNothing(on: day)) {
                            change { $0.toggleNothing(on: day) }
                        }
                    }
                    let unknown = log.unknownIDs(on: day).count
                    if unknown > 0 {
                        ChartCaption(TagComparison.unknownLine(unknown))
                    }
                    if saveFailed {
                        ChartCaption(TagComparison.saveFailed)
                    }
                    if let previous = undoLog {
                        HStack(spacing: Space.s) {
                            Text("Tag updated")
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                            Button("Undo") {
                                change({ $0 = previous }, recordUndo: false)
                            }
                            .font(DashFont.caption.weight(.semibold))
                        }
                    }
                }
                comparisons(log)
            } else if contents == .unreadable {
                VStack(spacing: Space.s) {
                    EmptyState(TagComparison.unreadable, symbol: "tag", context: "Daily tags")
                    Button { contents = DayTagStore.read() } label: {
                        Text("Try again")
                            .font(DashFont.body.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear {
            guard contents == nil || contents == .unreadable else { return }
            contents = readsFile ? DayTagStore.read() : DayTagFile.Contents.none
        }
        .onChange(of: day) { _, _ in
            saveFailed = false
            undoLog = nil
        }
    }

    /// Each tag with enough nights, one sentence for each measure, then the footer; before that, the line
    /// that says how far along the tags are.
    @ViewBuilder private func comparisons(_ log: DayTagLog) -> some View {
        let nights = trends.map {
            TagComparison.Night(day: $0.iso, inBedMinutes: $0.nightMinutes, restingHR: $0.restingHR)
        }
        let rows = TagComparison.rows(log: log, nights: nights, today: today, lastNightIn: lastNightIn)
        if rows.isEmpty {
            let progress = TagComparison.progress(log: log, nights: nights, today: today, lastNightIn: lastNightIn)
            ChartCaption(TagComparison.progressLine(days: progress.days, tags: progress.tags))
        } else {
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(rows, id: \.tag) { row in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(row.tag.label).font(DashFont.moduleTitle).foregroundStyle(Ink.primary)
                        ForEach(row.comparisons, id: \.measure) { comparison in
                            Text(TagComparison.sentence(comparison))
                                .font(DashFont.body)
                                .foregroundStyle(Ink.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                ChartCaption(TagComparison.footer)
            }
        }
    }

    /// Changes the tags and saves them. The screen changes only once the save worked, so it never shows a
    /// tap the file does not have; a failed save is said under the tags and read out by VoiceOver.
    private func change(_ edit: (inout DayTagLog) -> Void, recordUndo: Bool = true) {
        guard let was = contents, var log = was.shownLog else { return }
        let previous = log
        edit(&log)
        guard saves else {
            contents = .log(log)
            undoLog = recordUndo ? previous : nil
            return
        }
        do {
            try DayTagFile.save(log, to: try DayTagStore.url(), was: was)
            contents = .log(log)
            undoLog = recordUndo ? previous : nil
            saveFailed = false
        } catch {
            saveFailed = true
            AccessibilityNotification.Announcement(TagComparison.saveFailed).post()
        }
    }
}

/// One tag: its symbol and name, outlined (nothing in a card has a fill of its own). A tag that is on has
/// a checkmark in place of its symbol and a dark, thicker edge, so on and off differ in shape, not only
/// in colour. Both symbols are laid out, one of them hidden, so a tap never changes the button's width
/// and never moves a tag to another row.
struct TagButton: View {
    let label: String
    let symbol: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs) {
                ZStack {
                    Image(systemName: symbol).opacity(isOn ? 0 : 1)
                    Image(systemName: "checkmark").opacity(isOn ? 1 : 0)
                }
                .accessibilityHidden(true)
                Text(label)
            }
            .font(DashFont.body)
            .foregroundStyle(Ink.primary)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.xs)
            .frame(minHeight: 44)
            .overlay(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous)
                .strokeBorder(isOn ? Ink.primary : Surface.hairline, lineWidth: isOn ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Views in rows, as many to a row as fit, each row from the leading edge (the tags). A view wider than
/// the row gets the row's width.
struct TagFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let laid = arrangement(width: width, sizes: measured(subviews, width: width))
        return CGSize(width: proposal.width ?? laid.size.width, height: laid.size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measured(subviews, width: bounds.width)
        let laid = arrangement(width: bounds.width, sizes: sizes)
        for (k, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + laid.origins[k].x, y: bounds.minY + laid.origins[k].y),
                       anchor: .topLeading, proposal: ProposedViewSize(sizes[k]))
        }
    }

    /// Each view's own size, or its size at the row's width when it is wider than that.
    private func measured(_ subviews: Subviews, width: CGFloat) -> [CGSize] {
        subviews.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        }
    }

    /// Where each view goes, from the top leading corner, and the size of the whole.
    private func arrangement(width: CGFloat, sizes: [CGSize]) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}

/// One series through time, in the module pattern: title and latest value (or the crosshair's reading),
/// the line, its caption, and a VoiceOver summary. Draws nothing when the series is empty.
struct SeriesChart: View {
    let title: String
    let points: [ChartPoint]
    let unit: String
    let decimals: Int
    let color: Color
    let ink: Color
    let start: Date
    let end: Date
    let domain: ClosedRange<Double>
    let caption: String
    @Binding var scrub: Date?
    var haptics = false
    /// The explainer card behind the info button next to the title.
    var info: Explainer? = nil
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 120

    private var unitSuffix: String { unit.isEmpty ? "" : " " + unit }

    /// The reading nearest the crosshair, if one is within the gap that would break the line.
    private var selected: ChartPoint? {
        guard let scrub,
              let p = points.min(by: { abs($0.time.timeIntervalSince(scrub)) < abs($1.time.timeIntervalSince(scrub)) }),
              abs(p.time.timeIntervalSince(scrub)) <= DashboardDates.gapSeconds else { return nil }
        return p
    }

    private var titleValue: String {
        if let scrub {
            let p = selected
            let value = p.map { DashboardWording.number($0.value, decimals: decimals) + unitSuffix } ?? "no reading"
            return ringClockMinute(p?.time ?? scrub) + " · " + value
        }
        return "latest " + DashboardWording.number(points.last?.value, decimals: decimals) + unitSuffix
    }

    var body: some View {
        if !points.isEmpty {
            Module(title: title, value: titleValue, ink: ink, info: info) {
                Chart {
                    DashLine(points: points.map { LinePoint(id: $0.id, x: $0.time, y: $0.value, segment: $0.segment) },
                             color: color)
                    ScrubRule(x: scrub)
                }
                .chartXScale(domain: start...end)
                .chartYScale(domain: domain)
                .chartXAxis { clockAxis(every: 6) }
                .chartYAxis { dashYAxis(threeTicks(domain)) { DashboardWording.number($0, decimals: decimals) } }
                .chartXSelection(value: $scrub)
                .frame(height: chartHeight)
                .sensoryFeedback(.selection, trigger: haptics ? selected?.id : nil)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(DashboardWording.rangeSummary(points.map(\.value), unit: unit, decimals: decimals))
                ChartCaption(caption)
            }
        }
    }
}
