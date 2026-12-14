import Charts
import RingDiaryCore
import SwiftUI
import UniformTypeIdentifiers


/// The bar's title once the day header has scrolled away: the day, which also opens the list of days.
/// Nothing at all while the header is on screen. It always sits in the same toolbar item, so showing it
/// never rebuilds the page under it (the scroll position stays).
struct BarDayTitle: View {
    let shown: Bool
    let title: String
    let menu: Bool
    @ObservedObject var dash: DashboardModel
    let store: PhoneRingStore?

    var body: some View {
        if shown {
            if menu {
                Menu {
                    Picker("Day", selection: Binding(get: { dash.selected ?? "" },
                                                     set: { dash.choose($0, store: store) })) {
                        ForEach(dash.days.reversed(), id: \.self) { iso in
                            Text(DashboardWording.dayTitle(iso, today: dash.today ?? iso)).tag(iso)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Ink.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .tint(Ink.primary)
                .accessibilityLabel("Day shown")
                .accessibilityValue(title)
            } else {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }
}

/// While the first read runs: the hero and a score card's shapes, gently pulsing, never a bare
/// spinner. VoiceOver hears the one sentence.
struct LoadingCards: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            ScoreHero(heading: text,
                      scores: [
                          HeroScore(title: "Readiness", score: nil, color: Metric.readiness, band: "Loading"),
                          HeroScore(title: "Sleep", score: nil, color: Metric.sleep, band: "Loading"),
                          HeroScore(title: "Activity", score: nil, color: Metric.activity, band: "Loading"),
                      ],
                      note: nil)
                // A placeholder: its rings open no card, since the real hero replaces it (and would
                // close the card) as soon as the day is read.
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: Space.l) {
                ScoreHeader(title: "Readiness", score: nil, ink: Ink.secondary, label: "Loading")
                Text("Your scores and what shaped them appear here in a moment.")
                    .font(DashFont.body)
                ContributorRow(name: "Resting heart rate", value: 80, color: Surface.track)
                ContributorRow(name: "HRV balance", value: 80, color: Surface.track)
            }
            .dashCard()
        }
        .redacted(reason: .placeholder)
        .modifier(LoadingPulse())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// One of the Mac's three scores: the same header as the phone's score cards, and its reason.
struct ScoreCard: View {
    let title: String
    let score: Int?
    let ink: Color
    let label: String
    let reason: String?
    let footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            ScoreHeader(title: title, score: score, ink: ink, label: label)
            if let r = reason {
                Text(Wording.spacedDurations(r))   // arrives worded ("7h 05m"): the phone's own gap
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let f = footnote {
                Text(f).font(.footnote).foregroundStyle(Ink.secondary)
            }
        }
        .dashCard()
        .accessibilityElement(children: .combine)
    }
}

/// The morning note on its own, for a summary with a note but no scores yet.
struct NoteCard: View {
    let note: TodaySummary.Note

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Morning note").font(DashFont.cardTitle).foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            Text(Wording.spacedDurations(note.text)).font(DashFont.body).foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(Wording.noteAuthor(note))
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
            if note.newerData {
                Text("Newer data arrived after this note was written. The scores above show the latest.")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
            }
        }
        .dashCard()
    }
}

/// The Mac's last 7 days: Readiness and Sleep as two lines, named in the title row (no legend dots).
struct WeekStrip: View {
    let days: [TodaySummary.Day]
    @ScaledMetric(relativeTo: .body) var chartHeight: CGFloat = 140

    /// One line, broken where a day has no score. `offset` keeps the two lines' segments apart.
    func line(_ value: (TodaySummary.Day) -> Int?, offset: Int) -> [LinePoint<String>] {
        var out: [LinePoint<String>] = []
        var segment = offset
        for (k, d) in days.enumerated() {
            if let v = value(d) {
                out.append(LinePoint(id: k, x: WallClock.shortDay(d.date), y: Double(v), segment: segment))
            } else if let last = out.last, last.segment == segment {
                segment += 1
            }
        }
        return out
    }

    var body: some View {
        let readiness = line({ $0.readiness }, offset: 0)
        let sleep = line({ $0.sleep }, offset: 1_000)
        let labels = days.map { WallClock.shortDay($0.date) }
        let lowest = (readiness + sleep).map(\.y).min() ?? 50
        let lo = max(0, min(50, ((lowest - 10) / 10).rounded(.down) * 10))
        let spoken: String = (readiness.map { p -> String in "\(p.x) Readiness \(Int(p.y))" }
            + sleep.map { p -> String in "\(p.x) Sleep \(Int(p.y))" }).joined(separator: ", ")
        DashCard(title: "Last 7 days") {
            if readiness.isEmpty && sleep.isEmpty {
                EmptyState("No scores yet.")
            } else {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(spacing: 0) {
                        Text("Readiness").foregroundStyle(Metric.readinessInk)
                        Text("  ·  ").foregroundStyle(Ink.secondary)
                        Text("Sleep").foregroundStyle(Metric.sleepInk)
                    }
                    .font(DashFont.moduleTitle)
                    .accessibilityHidden(true)
                    Chart {
                        DashLine(points: readiness, color: Metric.readiness)
                        DashLine(points: sleep, color: Metric.sleep)
                    }
                    .chartXScale(domain: labels)
                    .chartYScale(domain: lo...100)
                    .chartXAxis { dayAxis(labels) }
                    .chartYAxis { dashYAxis(threeTicks(lo...100)) { DashboardWording.number($0, decimals: 0) } }
                    .frame(height: chartHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Readiness and Sleep over the last 7 days")
                    .accessibilityValue(spoken)
                    ChartCaption(DashboardWording.Caption.weekStrip)
                }
            }
        }
    }
}
