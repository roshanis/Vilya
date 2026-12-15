import Accessibility
import Charts
import RingDiaryCore
import RingKit
import SwiftUI

// The phone's dashboard cards: what the Mac's dashboard shows, laid out for a phone with the design
// system in DesignSystem.swift (docs/APP-DESIGN.md). Every chart has a one-line caption saying what it
// is, and a VoiceOver label with a summary of its values. Nothing here changes a number.

// MARK: - The day header

/// The chosen day as a large title that opens the list of days with data, and one quiet line under it
/// ("Mon 16 Nov · synced 07:42"). Swipe on the cards, or VoiceOver's adjust, moves a day.
struct DayHeader: View {
    @ObservedObject var dash: DashboardModel
    let store: PhoneRingStore?
    let subtitle: String?
    var updating = false

    func title(_ iso: String) -> String {
        DashboardWording.dayTitle(iso, today: dash.today ?? iso)
    }

    private var canJumpToToday: Bool {
        guard let today = dash.today else { return false }
        return dash.selected != today && dash.days.contains(today)
    }

    private func jumpToToday() {
        guard let today = dash.today, dash.selected != today, dash.days.contains(today) else { return }
        dash.choose(today, store: store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Menu {
                    Picker("Day", selection: Binding(get: { dash.selected ?? "" },
                                                     set: { dash.choose($0, store: store) })) {
                        ForEach(dash.days.reversed(), id: \.self) { iso in
                            Text(title(iso)).tag(iso)
                        }
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(dash.selected.map(title) ?? "Today")
                            .font(.largeTitle.bold())
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Image(systemName: "chevron.down")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Ink.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .tint(Ink.primary)
                .accessibilityLabel("Day shown")
                .accessibilityValue(dash.selected.map { DashboardWording.longDay($0) } ?? "")
                .accessibilityHint("Swipe up or down to move between days with ring data.")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: dash.move(1, store: store)
                    case .decrement: dash.move(-1, store: store)
                    @unknown default: break
                    }
                }
                if canJumpToToday {
                    Spacer(minLength: Space.xs)
                    Button("Today") { jumpToToday() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Surface.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Surface.hairline, lineWidth: 1))
                        .accessibilityLabel("Return to today")
                }
            }
            SubtitleLine(text: subtitle, updating: updating)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A screen's large title without a day menu (the Mac's summary is always today).
struct PageHeader: View {
    let title: String
    let subtitle: String?
    var updating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.largeTitle.bold())
                .foregroundStyle(Ink.primary)
                .accessibilityAddTraits(.isHeader)
            SubtitleLine(text: subtitle, updating: updating)
        }
        .padding(.leading, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Mon 16 Nov · synced 07:42", or "… · updating…" with a small spinner while a sync runs.
struct SubtitleLine: View {
    let text: String?
    var updating = false

    var body: some View {
        if text != nil || updating {
            HStack(spacing: 6) {
                if let text {
                    Text(text).font(.footnote).foregroundStyle(Ink.secondary)
                }
                if updating {
                    ProgressView().controlSize(.mini)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Scores

/// One of the three scores at the top of Today.
struct HeroScore: Identifiable {
    var id: String { title }
    let title: String
    let score: Int?
    let color: Color
    let band: String
    /// Today's Activity until its steps were read at or after 21:00: "In progress", faded ring, never a
    /// band colour.
    var inProgress = false
    /// Today's Activity: when its steps were read ("07:42"), added to the explainer's "Yours" line.
    var asOf: String? = nil
    /// Today's Activity while in progress: the day's steps so far, shown at the top of Today in place of
    /// a score that is low only because the day has just begun. The score stays in the Activity card.
    var stepsSoFar: Int? = nil

    /// The score's colour as text: the ink variant, which passes contrast in light mode.
    var ink: Color {
        switch title {
        case "Readiness": return Metric.readinessInk
        case "Sleep": return Metric.sleepInk
        case "Activity": return Metric.activityInk
        default: return color
        }
    }
}

/// The top of Today: the first score (Readiness) as one large, calm number with "Compared with you: 5 above
/// your usual" under it (`UsualComparison`: the person's own last 28 days, never other people), the other
/// scores (Sleep, Activity) smaller in one row below, the vitals strip (this phone's own days only), the
/// morning note's first sentence, and the calibrating pill. Nothing was removed from the three-ring hero:
/// the same three scores, bands, taps and long presses. Tapping a score, or a column of the strip, opens
/// its explainer card (MetricExplainers.swift). VoiceOver reads the scores as one element, with one action
/// per score that opens its card, then one sentence per vital, then the note. At accessibility text sizes
/// the scores stack as rows with their rings, as before.
struct ScoreHero: View {
    let heading: String
    let scores: [HeroScore]
    let note: TodaySummary.Note?
    /// The strip's vitals (`DayPage.stripVitals`). Empty for the Mac's summary, which has none, and then
    /// the strip is left out. A missing value shows as "–" ("no reading yet"), even when all four are.
    var vitals: [VitalBlock] = []
    var calibratingNights: Int? = nil
    /// The day shown and the trend series, for long-press score comparisons (yesterday, 7-day, 30-day).
    var dayISO: String? = nil
    var trends: [TrendDay] = []
    /// Today's date as the day list has it. The line against the usual is shown only for a day whose 28
    /// earlier days are all among `trends` (`UsualComparison.windowIsLoaded`): today and yesterday.
    var todayISO: String? = nil
    /// The first score's card data (its parts and one-line reason), for "Why this score?". Nil where the
    /// parts are not known (the Mac's summary, the loading placeholder), and then the link is left out.
    var leadBlock: ScoreBlock? = nil
    /// Sample mode only (screenshots): the card that opens by itself once the hero is on screen
    /// (TodayView.demoExplainer). Always nil in normal use.
    var demoExplainer: Explainer? = nil
    /// The clock now as a minute of the day, for today's page only (nil for any other day): from 18:00
    /// the Ambient look shows the evening page (`AmbientLook`).
    var minuteOfDay: Int? = nil
    /// The day's steps, for the evening recap.
    var daySteps: Int? = nil
    @AppStorage(AmbientLook.key) private var lookRaw = AmbientLook.defaultLook.rawValue
    /// Sample mode only: the demo card has opened once this launch, so a later appear (back from another
    /// tab, a swipe to another day) never opens it again.
    @MainActor private static var demoCardOpened = false
    @Environment(\.dynamicTypeSize) var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.redactionReasons) private var redactionReasons
    @State var noteExpanded = false
    @State var explainer: ExplainerRequest? = nil
    @State var pointsRequest: ScorePointsRequest? = nil

    /// The first score's parts as points, when they are known and the score is not in progress.
    private var leadPoints: ScorePointsRequest? {
        // With Privacy mode on the page shows placeholders, so the sheet with its numbers is not offered.
        guard !redactionReasons.contains(.placeholder),
              let lead = scores.first, !lead.inProgress, let block = leadBlock,
              let points = ScorePoints.compute(score: lead.score,
                                               parts: block.parts.map { (name: $0.name, value: $0.value) })
        else { return nil }
        return ScorePointsRequest(title: lead.title, points: points, color: lead.color, usual: usual(for: lead),
                                  insight: block.insight)
    }

    /// What changed overnight next to the person's own usual (`OvernightChange`), from the day's row of the
    /// trend series and the nights before it. Nil without that row, with too little history, or for a day
    /// whose 28 earlier days were not all read (as the usual line).
    private var overnightLine: String? {
        guard let dayISO, usualWindowLoaded, let day = trends.first(where: { $0.iso == dayISO }) else { return nil }
        return OvernightChange.sentence(
            day: dayISO, asleepMinutes: day.asleepMinutes,
            nights: trends.map { OvernightChange.Night(iso: $0.iso, asleepMinutes: $0.asleepMinutes) },
            restingHR: .init(value: day.restingHR, usual: day.restingBand),
            hrv: .init(value: day.hrv, usual: day.hrvBand),
            temperature: .init(value: day.temp, usual: day.tempBand))
    }

    /// The Ambient backdrop for this day, from where the first score stands next to the person's usual
    /// and, for today, the clock. Nil for Plain, and nil while the page is covered (Privacy mode, the
    /// check-in wait): a tint would give away what the placeholders hide.
    private var mood: AmbientLook.Mood? {
        guard !redactionReasons.contains(.placeholder) else { return nil }
        return AmbientLook.mood(look: AmbientLook.look(stored: lookRaw),
                                standing: scores.first.flatMap { usual(for: $0) }?.standing,
                                minuteOfDay: minuteOfDay)
    }

    /// The first score is the person's highest of the 28 days before (words in both looks, a ring around the sun
    /// in Ambient). Never while covered, in progress, or for a day whose window was not read.
    private var isBest: Bool {
        guard !redactionReasons.contains(.placeholder), let dayISO, usualWindowLoaded,
              let lead = scores.first, !lead.inProgress else { return false }
        return AmbientLook.isPersonalBest(day: dayISO, score: lead.score, points: points(for: lead))
    }

    /// The sentence under the scores: what changed overnight, or from 18:00 on today's page in the
    /// Ambient look the day's short recap. One slot, so the page keeps its shape through the day.
    private var dayLine: String? {
        if mood == .evening, let lead = scores.first,
           let recap = AmbientLook.eveningRecap(steps: daySteps, readiness: lead.score, usual: usual(for: lead)) {
            return recap
        }
        return overnightLine
    }

    var body: some View {
        let ax = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: Space.l) {
            Group {
                if ax {
                    VStack(alignment: .leading, spacing: Space.l) {
                        ForEach(scores) { s in scoreButton(s) { column(s) } }
                    }
                } else {
                    VStack(spacing: Space.l) {
                        if let lead = scores.first {
                            scoreButton(lead) { leadColumn(lead) }
                        }
                        if scores.count > 1 {
                            Hairline()
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(Array(scores.dropFirst().enumerated()), id: \.element.id) { item in
                                    if item.offset > 0 { StatDivider() }
                                    scoreButton(item.element) { smallColumn(item.element) }
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenLabel)
            .accessibilityActions {
                ForEach(scores) { s in
                    Button("About \(s.title)") { explain(s) }
                }
            }
            if let line = dayLine {
                Text(line)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .multilineTextAlignment(ax ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: ax ? .leading : .center)
            }
            if let request = leadPoints {
                Button { pointsRequest = request } label: {
                    HStack(spacing: 4) {
                        Text("Why this score?")
                        Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }
                    .font(DashFont.body)
                    .foregroundStyle(Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !vitals.isEmpty {
                Hairline()
                VitalStrip(vitals: vitals) { kind in
                    explainer = ExplainerRequest(explainer: Explainer(kind),
                                                 current: vitals.first { $0.kind == kind }?.spoken)
                }
            }
            if let note {
                Hairline()
                noteView(note)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Wording.spacedDurations(note.text))
            }
            if let calibratingNights {
                // Its own VoiceOver element: the full calibrating sentence.
                CalibratingPill(nights: calibratingNights)
            }
        }
        // The card style (DashCardStyle), written out so the Ambient look's backdrop sits between the
        // card's fill and its text: the artwork is painted behind every label, never over one.
        .padding(Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Surface.card
                if let mood { AmbientBackdrop(mood: mood, glow: isBest) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
            .strokeBorder(Surface.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .contain)
        .sheet(item: $explainer) { r in
            ExplainerCard(explainer: r.explainer, current: r.current)
        }
        .sheet(item: $pointsRequest) { r in
            ScorePointsSheet(request: r)
        }
        // Privacy mode turned on while the sheet is open: the sheet goes too.
        .onChange(of: redactionReasons.contains(.placeholder)) { _, hidden in
            if hidden { pointsRequest = nil }
        }
        .task {
            // Sample mode only: open one card, as a tap would, once the page has settled. Once per launch.
            guard let demo = demoExplainer, !Self.demoCardOpened else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, !Self.demoCardOpened, explainer == nil else { return }
            Self.demoCardOpened = true
            if let s = scores.first(where: { Explainer(score: $0.title) == demo }) {
                explain(s)
            } else {
                explainer = ExplainerRequest(explainer: demo,
                                             current: vitals.first { Explainer($0.kind) == demo }?.spoken)
            }
        }
    }

    /// Opens a score's explainer card, with the score it was opened from ("Today: 82 out of 100 · Good").
    private func explain(_ s: HeroScore) {
        guard let e = Explainer(score: s.title) else { return }
        explainer = ExplainerRequest(explainer: e,
                                     current: s.score.map { (score: Int) -> String in
                                         let asOf = s.asOf.map { (time: String) -> String in " · as of " + time } ?? ""
                                         return "\(heading): \(score) out of 100 · \(s.band)" + asOf
                                     })
    }

    /// Yesterday, 7-day average, and 30-day average for the long-press menu on a score ring.
    private func comparison(for s: HeroScore) -> ScoreComparison? {
        guard let dayISO, !trends.isEmpty else { return nil }
        return ScoreComparison.compute(day: dayISO, points: points(for: s))
    }

    /// A score as a button: a tap opens its card, a long press shows yesterday and the averages.
    private func scoreButton<Content: View>(_ s: HeroScore, @ViewBuilder label: () -> Content) -> some View {
        Button { explain(s) } label: { label() }
            .buttonStyle(.plain)
            .contextMenu {
                if let comp = comparison(for: s) {
                    Section(s.title) {
                        ForEach(comp.lines, id: \.self) { item in
                            Text(item)
                        }
                    }
                    Divider()
                }
                Button("About \(s.title)") { explain(s) }
            }
    }

    /// The day's score next to the person's own usual (the 28 days before), or nil: no score, a score
    /// still in progress, or too few earlier days.
    private func usual(for s: HeroScore) -> UsualComparison? {
        guard let dayISO, !s.inProgress, usualWindowLoaded else { return nil }
        return UsualComparison.compute(day: dayISO, score: s.score, points: points(for: s))
    }

    /// The day's 28 earlier days are all in `trends` (it holds `DashboardDay.defaultDays` calendar days
    /// ending today).
    private var usualWindowLoaded: Bool {
        guard let dayISO, let todayISO else { return false }
        return UsualComparison.windowIsLoaded(day: dayISO, today: todayISO, loadedDays: DashboardDay.defaultDays)
    }

    private func points(for s: HeroScore) -> [TrendScorePoint] {
        trends.map { d in
            let value: Int?
            switch s.title {
            case "Readiness": value = d.readiness
            case "Sleep": value = d.sleep
            case "Activity": value = d.activity
            default: value = nil
            }
            return TrendScorePoint(iso: d.iso, score: value)
        }
    }

    /// The first score: its name, one large number, the band word and the line against the person's usual.
    /// The line's place is always kept (the learning line, or an empty line), so the layout never shifts.
    private func leadColumn(_ s: HeroScore) -> some View {
        let line = leadLine(s)
        return VStack(spacing: Space.xs) {
            Text(s.title.uppercased())
                .font(.footnote.weight(.medium))
                .tracking(1.4)
                .foregroundStyle(Ink.secondary)
            Text(s.score.map(String.init) ?? "–")
                .font(DashFont.leadNumber)
                .foregroundStyle(s.score == nil ? Ink.secondary : Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            bandLine(s)
            Text(line)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Space.m)
                .padding(.vertical, 6)
                .background(Surface.hairline.opacity(line == " " ? 0 : 0.6), in: Capsule())
                .padding(.top, Space.xs)
            if isBest {
                Text(AmbientLook.bestLine)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    /// "Compared with you: 5 above your usual", or "Learning your usual: 3 of 7 days" while there are too
    /// few earlier days, or one space (the line keeps its height) when there is nothing to say.
    private func leadLine(_ s: HeroScore) -> String {
        if let u = usual(for: s) { return u.line }
        if let dayISO, s.score != nil, !trends.isEmpty, usualWindowLoaded,
           let learning = UsualComparison.learningLine(day: dayISO, points: points(for: s)) {
            return learning
        }
        return " "
    }

    /// A smaller score under the first: the number in the score's ink, its name, and "3 above usual" (or
    /// the band word when there is no usual yet, or "In progress").
    private func smallColumn(_ s: HeroScore) -> some View {
        let steps = TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)
        return VStack(spacing: 2) {
            Text(steps ?? s.score.map(String.init) ?? "–")
                .font(DashFont.heroNumber)
                .foregroundStyle(steps == nil && s.score == nil ? Ink.secondary : s.ink)
                .opacity(steps == nil && s.inProgress ? inProgressOpacity(colorScheme) : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            Text(s.title).font(.footnote).foregroundStyle(Ink.secondary)
            if steps != nil {
                Text(TodayHeroWording.stepsSoFarCaption)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                bandLine(s)
            }
            if let u = usual(for: s) {
                Text(u.shortLine)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    /// Accessibility text sizes: one row per score, its ring beside its name, band and usual line.
    private func column(_ s: HeroScore) -> some View {
        let isLead = s.id == scores.first?.id
        let steps = isLead ? nil : TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar)
        let line = isLead ? leadLine(s) : (usual(for: s)?.shortLine ?? " ")
        return HStack(spacing: Space.m) {
            if let steps {
                // As at standard sizes: the steps so far, never a score that is low only because the day
                // has just begun.
                Text(steps)
                    .font(DashFont.heroNumber)
                    .foregroundStyle(s.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                ScoreRing(score: s.score, color: s.color, inProgress: s.inProgress, size: 56)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.footnote).foregroundStyle(Ink.secondary)
                if steps != nil {
                    Text(TodayHeroWording.stepsSoFarCaption)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Ink.secondary)
                } else {
                    bandLine(s)
                }
                if line != " " {
                    Text(line)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isLead, isBest {
                    // The same sentence as at standard sizes, so large text loses nothing.
                    Text(AmbientLook.bestLine)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    /// The band word in plain ink; a small symbol only when it needs attention.
    @ViewBuilder private func bandLine(_ s: HeroScore) -> some View {
        let band = Wording.band(s.score)
        HStack(spacing: 3) {
            if !s.inProgress && (band == .fair || band == .low) {
                Image(systemName: "exclamationmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(band == .low ? Status.low : Status.fair)
            }
            Text(s.band)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(s.inProgress ? Ink.secondary : Ink.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder private func noteView(_ note: TodaySummary.Note) -> some View {
        // The note arrives worded ("7h 54m"): shown with the phone's own gap ("7 h 54 m").
        let text = Wording.spacedDurations(note.text)
        let parts = DashboardWording.firstSentence(text)
        VStack(alignment: .leading, spacing: Space.s) {
            if noteExpanded || parts.rest.isEmpty {
                Text(text)
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // The first sentence with a quiet "More" at its end, not a bold button on a line of its own.
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { noteExpanded = true }
                } label: {
                    (Text(parts.first + "  ").foregroundStyle(Ink.primary)
                        + Text("More").foregroundStyle(Ink.secondary))
                        .font(DashFont.body)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
            }
            Text(Wording.noteAuthor(note))
                .font(DashFont.caption)
                .foregroundStyle(Ink.secondary)
            if note.newerData {
                Text("Newer data arrived after this note was written. The scores above show the latest.")
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The rings' one sentence. The calibrating pill and the note are their own elements after it.
    private var spokenLabel: String {
        var parts = [heading]
        for s in scores {
            if s.id != scores.first?.id,
               let steps = TodayHeroWording.stepsSoFar(inProgress: s.inProgress, steps: s.stepsSoFar) {
                parts.append(TodayHeroWording.spokenStepsSoFar(title: s.title, steps: steps))
                continue
            }
            var part = "\(s.title) \(s.score.map(String.init) ?? "no score"), \(s.band.lowercased())"
            if s.id == scores.first?.id {
                // What the line under the large number shows: the usual, or "Learning your usual: 3 of 7 days".
                let line = leadLine(s)
                if line != " " { part += ". \(line)" }
                if isBest { part += ". \(AmbientLook.bestLine)" }
            } else if let u = usual(for: s) {
                part += ", \(u.shortLine)"
            }
            parts.append(part)
        }
        return parts.joined(separator: ". ")
    }
}

/// A score's card under the hero: the 07 header ("Readiness … **90** Good"), the one-line reason, two
/// contributor rows (any the reason names as outside its normal range first, then the weakest), and the
/// rest behind "All contributors". A contributor with a note (HRV and
/// resting heart rate against the normal range) shows it under its bar; a block with a method note
/// ends with it, collapsed ("How Readiness works").
struct ScoreDetailCard: View {
    let title: String
    let block: ScoreBlock
    let color: Color
    let ink: Color
    let label: String
    /// Today's Activity in progress (`DashboardWording.activityInProgress`): its contributor bars are
    /// faded like the hero's ring, never amber or red, because a morning is not a failure.
    let inProgress: Bool
    @SceneStorage var expanded: Bool
    @State private var methodExpanded = false

    init(title: String, block: ScoreBlock, color: Color, ink: Color, label: String, inProgress: Bool = false) {
        self.title = title
        self.block = block
        self.color = color
        self.ink = ink
        self.label = label
        self.inProgress = inProgress
        _expanded = SceneStorage(wrappedValue: false, "contributors.\(title)")
    }

    /// The rows above "All contributors": the flagged ones first (the insight names them, so their bars
    /// are never hidden), then the weakest of the rest, two rows in all (DashboardWording.shownContributors).
    /// Under the disclosure: the others in the Mac's order.
    private var split: (weakest: [ScoreBlock.Part], rest: [ScoreBlock.Part]) {
        let names = DashboardWording.shownContributors(block.parts.map { (name: $0.name, value: $0.value) },
                                                       flagged: block.flagged)
        let shown = names.compactMap { name in block.parts.first { $0.name == name } }
        return (shown, block.parts.filter { !names.contains($0.name) })
    }

    var body: some View {
        let parts = split
        VStack(alignment: .leading, spacing: Space.l) {
            ScoreHeader(title: title, score: block.score, ink: ink, label: label)
            if let confidence = block.confidence, !inProgress {
                Label {
                    Text(confidence.line)
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .font(DashFont.caption)
                        .foregroundStyle(Ink.secondary)
                }
            }
            Text(block.insight)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !parts.weakest.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    ForEach(parts.weakest) { part in
                        ContributorRow(name: DashboardWording.partLabel(part.name), value: part.value, color: color,
                                       inProgress: inProgress, note: block.notes[part.name])
                    }
                }
            }
            if !parts.rest.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: Space.m) {
                        ForEach(parts.rest) { part in
                            ContributorRow(name: DashboardWording.partLabel(part.name), value: part.value,
                                           color: color, inProgress: inProgress, note: block.notes[part.name])
                        }
                    }
                    .padding(.top, Space.m)
                } label: {
                    Text("All contributors").font(DashFont.body).foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
            }
            if let methodTitle = block.methodTitle, !block.method.isEmpty {
                DisclosureGroup(isExpanded: $methodExpanded) {
                    VStack(alignment: .leading, spacing: Space.s) {
                        ForEach(Array(block.method.enumerated()), id: \.offset) { item in
                            Text(item.element)
                                .font(DashFont.caption)
                                .foregroundStyle(Ink.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, Space.s)
                } label: {
                    Text(methodTitle).font(DashFont.body).foregroundStyle(Ink.secondary)
                }
                .tint(Ink.secondary)
            }
        }
        .dashCard()
    }
}

/// "Readiness                **90** Good": the card title, the score in the metric's ink, the band
/// in grey. VoiceOver keeps "out of 100".
struct ScoreHeader: View {
    let title: String
    let score: Int?
    let ink: Color
    let label: String

    var body: some View {
        // At large text sizes the score and band move under the title rather than squeezing it.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                titleText
                Spacer(minLength: Space.s)
                scoreText
                labelText
            }
            VStack(alignment: .leading, spacing: 2) {
                titleText
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    scoreText
                    labelText
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(score.map { "\($0) out of 100, \(label)" } ?? label)
        .accessibilityAddTraits(.isHeader)
    }

    private var titleText: some View {
        Text(title).font(DashFont.cardTitle).foregroundStyle(Ink.primary)
    }

    private var scoreText: some View {
        Text(score.map(String.init) ?? "–")
            .font(DashFont.rowNumber)
            .lineLimit(1)
            .foregroundStyle(score == nil ? Ink.secondary : ink)
    }

    private var labelText: some View {
        Text(label).font(DashFont.body).foregroundStyle(Ink.secondary)
    }
}

/// One contributor: its name and value, with a full-width bar under them. A weak part's bar turns
/// amber or red (the Mac's rule); a good one stays in the score's colour. While the score is still in
/// progress, every bar is the score's colour, faded. An optional note (the normal-range status) sits
/// under the bar in grey, with no colour of its own; VoiceOver reads it after the value.
struct ContributorRow: View {
    let name: String
    let value: Int
    let color: Color
    var inProgress = false
    var note: String?
    @Environment(\.colorScheme) var colorScheme

    private var barColor: Color {
        if inProgress { return color.opacity(inProgressOpacity(colorScheme)) }
        switch DashboardWording.partTone(value) {
        case .good: return color
        case .fair: return Status.fair
        case .low: return Status.low
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(DashFont.body).foregroundStyle(Ink.primary)
                Spacer(minLength: Space.s)
                Text("\(value)").font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary)
            }
            PercentBar(value: value, color: barColor)
            if let note {
                Text(note)
                    .font(DashFont.caption)
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(note.map { "\(value) out of 100. \($0)" } ?? "\(value) out of 100")
    }
}
