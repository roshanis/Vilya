import Charts
import RingDiaryCore
import SwiftUI
import UniformTypeIdentifiers

/// The three tabs, once there is something to show: Today (how am I today?), Trends (the last 7 or 30
/// days) and Ring (the ring, its battery and the settings). Trends and the battery don't depend on the
/// chosen day, so the tabs share one DashboardModel.
enum AppTab: Hashable {
    case today, trends, ring
}

struct MainTabs: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @StateObject var dash = DashboardModel()
    @State var tab: AppTab = .today

    /// Re-tapping the Today tab while already on Today jumps back to the current date.
    private var tabSelection: Binding<AppTab> {
        Binding(get: { tab }, set: { next in
            if next == .today && tab == .today, let today = dash.today, dash.selected != today,
               dash.days.contains(today) {
                dash.choose(today, store: ring.dashboardStore)
            }
            tab = next
        })
    }

    var body: some View {
        TabView(selection: tabSelection) {
            TodayView(dash: dash)
                .tabItem { Label("Today", systemImage: "sun.max") }
                .tag(AppTab.today)
            TrendsScreen(dash: dash)
                .tabItem { Label("Trends", systemImage: "chart.line.uptrend.xyaxis") }
                .tag(AppTab.trends)
            RingScreen(dash: dash)
                .tabItem { Label("Ring", systemImage: "circle.circle") }
                .tag(AppTab.ring)
        }
        .task(id: ring.phoneDataVersion) {
            dash.reload(store: ring.dashboardStore)
        }
        .task {
            // Just set up with the ring and none chosen yet: open where Choose my ring lists the rings, unless a
            // notification tap has already chosen the tab.
            if !model.isDemo, tab == .today, ring.startedWithRing, !ring.hasRing, !model.hasFolder { tab = .ring }
            // Sample mode only (screenshots): open the tab the screenshot shows.
            guard model.isDemo, let screen = model.demoScreen else { return }
            switch screen {
            case "trends", "trends-day", "trends-recovery", "trends-week", "trends-week-more": tab = .trends
            case "battery", "battery-nights", "settings", "ring-mac", "ring-backups", "doctor-report": tab = .ring
            default: break
            }
        }
        // A tap on the Monday notification (NotificationRouter): open the tab it asked for, also when the
        // tap came before the tabs appeared (a tap that launched the app), and clear the request.
        .onChange(of: ring.requestedTab, initial: true) { _, requested in
            guard let requested else { return }
            tab = requested
            ring.requestedTab = nil
        }
        // A tap on the home screen widget: Today, on the day the tile showed. Opening the app this way runs
        // exactly what opening it from its icon runs; no sync rule changes.
        .onOpenURL { url in
            guard WidgetShare.opensToday(url) else { return }
            tab = .today
            if ring.phoneHasData { ring.preferredSource = .ring }
            dash.open(day: WidgetShare.requestedDay(url), store: ring.dashboardStore)
        }
    }
}

/// Pull down to sync, the same on Today, Trends and the Ring tab: the Mac's summary and this phone's days
/// are read again (also the retry after a failed read), and with a ring chosen "Sync now" starts and is
/// awaited until finished, the one the Ring tab's button starts (`RingSyncModel.syncNowAndWait`). It asks
/// the ring nothing else.
@MainActor
enum PullToSync {
    static func run(summary: SummaryModel, dash: DashboardModel, ring: RingSyncModel) async {
        summary.reload()
        dash.reload(store: ring.dashboardStore)
        if ring.hasRing { await ring.syncNowAndWait() }
    }
}

/// When the chart crosshair last moved, so a horizontal drag on a chart never also swipes the day.
/// A plain reference: writing it never redraws the screen.
final class ScrubClock {
    var at = Date.distantPast
}

/// The Today tab. With ring data on this phone it shows the phone's own dashboard for any of the last
/// 30 days with data. Without it, or when the person picks "Your Mac", it shows the summary the Mac
/// wrote, with a note when the Mac stopped syncing.
struct TodayView: View {
    @EnvironmentObject var model: SummaryModel
    @EnvironmentObject var ring: RingSyncModel
    @ObservedObject var dash: DashboardModel
    @State var picking = false
    @State var scrolled = false
    @State var scrubClock = ScrubClock()
    /// Score revision detail sheet when the user taps a "score changed" notice.
    @State var shownRevision: ScoreRevision? = nil
    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @AppStorage(DisplayPreferences.compactDashboardKey) private var compactDashboard = false
    /// "Check in before the score" (CheckInFirst): the switch, the day skipped, and today's answer as the
    /// check-in card last reported it.
    @AppStorage(CheckInFirst.enabledKey) private var checkInFirst = false
    @AppStorage(CheckInFirst.skippedDayKey) private var checkInSkippedDay = ""
    @State private var checkInAnswer = CheckInFirst.Answer.unknown
    /// The day `checkInAnswer` was reported for: it counts for that day only.
    @State private var checkInAnswerDay: String? = nil

    /// The check-in card's report for `day`. An answer cleared after it was given counts as a skip, so
    /// numbers already seen are not covered again.
    private func noteCheckIn(_ answer: CheckInFirst.Answer, day: String) {
        let was = CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer)
        if CheckInFirst.clearedAfterAnswer(was: was, now: answer) { checkInSkippedDay = day }
        checkInAnswer = answer
        checkInAnswerDay = day
    }

    /// Whether `day`'s numbers wait for the check-in (CheckInFirst), on the dashboard and on the phone
    /// summary shown before the dashboard is read.
    private func checkInWaits(day: String, isToday: Bool, demoCheckIn: Bool = false) -> Bool {
        CheckInFirst.waits(enabled: checkInFirst || demoCheckIn, isToday: isToday,
                           sample: ring.isDemo && !demoCheckIn,
                           answer: CheckInFirst.answer(for: day, reportedDay: checkInAnswerDay, reported: checkInAnswer),
                           skippedDay: checkInSkippedDay, day: day)
    }

    private var sectionSpacing: CGFloat { compactDashboard ? Space.m : Space.xl }

    var source: TodaySource { ring.source(macSummary: model.summary) }

    /// The day the cards show: "Today", "Yesterday" or "Sat 14 Nov". For the Mac's summary, uses the
    /// same `macTitle` calculation as the page header so scrolling never relabels "Yesterday" as "Today".
    var screenTitle: String {
        switch source {
        case .ring:
            guard let day = dash.selected, let today = dash.today else { return "Today" }
            return DashboardWording.dayTitle(day, today: today)
        case .mac:
            return model.summary.map(macTitle) ?? "Today"
        case .none:
            return "Today"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: sectionSpacing) {
                        switch source {
                        case .ring:
                            phoneContent(proxy)
                        case .mac:
                            if let s = model.summary { macContent(s, proxy: proxy) }
                        case .none:
                            noneContent
                        }
                    }
                    .padding(.top, Space.xs)
                    .padding(.bottom, Space.xxl)
                }
                .dashPage()
                .onScrollGeometryChange(for: Bool.self) { g in
                    g.contentOffset.y + g.contentInsets.top > 56
                } action: { _, isScrolled in
                    scrolled = isScrolled
                }
                .refreshable {
                    await PullToSync.run(summary: model, dash: dash, ring: ring)
                }
                .task { await demoScroll(proxy) }
            }
            .navigationTitle(scrolled ? screenTitle : "")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shownRevision) { rev in
                ScoreRevisionSheet(revision: rev)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    sourceMenu
                }
                ToolbarItem(placement: .principal) {
                    // Empty at the top of the page (the day header is the title there), so no stray
                    // chevron sits in the bar. Once the header has scrolled away: the day, and its menu.
                    BarDayTitle(shown: scrolled, title: screenTitle,
                                menu: source == .ring && !dash.days.isEmpty,
                                dash: dash, store: ring.dashboardStore)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    model.usePickedFolder(url)
                }
            }
        }
    }

    // MARK: this phone

    @ViewBuilder func phoneContent(_ proxy: ScrollViewProxy) -> some View {
        if let index = dash.index {
            let shownDay = dash.selected ?? index.today
            let daySub: String? = {
                if ring.isSyncing && shownDay == index.today, let stage = ring.syncStageLabel {
                    let long = DashboardWording.longDay(shownDay)
                    return DashboardWording.dayTitle(shownDay, today: index.today) == long ? stage : "\(long) · \(stage)"
                }
                return DashboardWording.daySubtitle(shownDay, today: index.today, synced: syncedClock,
                                                    updating: ring.isSyncing)
            }()
            DayHeader(dash: dash, store: ring.dashboardStore,
                      subtitle: daySub,
                      updating: ring.isSyncing && shownDay == index.today)
            banners
            if let page = dash.shownPage {
                dayCards(page, today: index.today, proxy: proxy)
                    .privacyCover(privacyMode)
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in
                        // A drag that moved a chart's crosshair is not a swipe.
                        guard Date().timeIntervalSince(scrubClock.at) > 0.6 else { return }
                        let dx = v.translation.width, dy = v.translation.height
                        guard abs(dx) > 80, abs(dx) > abs(dy) * 2 else { return }
                        dash.move(dx < 0 ? 1 : -1, store: ring.dashboardStore)
                    })
            } else if dash.busy {
                // Never the previous day's cards under this day's title.
                dayNotice("Your ring is syncing… this day appears when it ends.", spinning: true)
            } else if dash.failed {
                dayNotice(Self.readFailed, spinning: false)
            } else if let previous = dash.page {
                // The chosen day is being read (a moment): the previous day stays in place, dimmed,
                // so the screen doesn't jump. VoiceOver skips it, so it is never read as this day.
                dayCards(previous, today: index.today, proxy: proxy, live: false)
                    .privacyCover(privacyMode)
                    .opacity(0.4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                LoadingCards(text: "Reading your ring data…")
            }
        } else if let s = ring.phoneSummary {
            // No dashboard yet (still being read, or a sync runs on a phone without WAL): the scores as before.
            PageHeader(title: "Today", subtitle: ring.lastSync.map { RingWording.fromRing(syncedAt: $0.at) },
                       updating: ring.isSyncing)
            banners
            // The same check-in decision as the dashboard, so this page never shows the morning's numbers
            // first. It is today's page by its title; Privacy mode covers it as well.
            let day = String(WallClock.isoMinute(DashboardDates.fixedNow ?? Date()).prefix(10))
            let waiting = checkInWaits(day: day, isToday: true)
            if waiting {
                MorningCheckInCard(day: day, trends: [], saves: !ring.isDemo, readsFile: !ring.isDemo, waiting: true,
                                   onAnswer: { noteCheckIn($0, day: day) }, onSkip: { checkInSkippedDay = day })
            }
            Group {
                summaryCards(s, proxy: proxy)
            }
            .redacted(reason: waiting ? .placeholder : [])
            .privacyCover(privacyMode)
            .allowsHitTesting(!waiting)
            .accessibilityHidden(waiting)
        } else if dash.failed {
            PageHeader(title: "Today", subtitle: nil)
            banners
            dayNotice(Self.readFailed, spinning: false)
        } else {
            PageHeader(title: "Today", subtitle: dash.busy ? "Your ring is syncing…" : "Reading your ring data…",
                       updating: true)
            banners
            LoadingCards(text: dash.busy ? "Your ring is syncing…" : "Reading your ring data…")
        }
        footer(lastSync: nil)
            .id("end")
    }

    static let readFailed = "Couldn't read your ring data just now. Pull down to try again."

    /// "07:42", or "yesterday 07:42": when this phone last synced the ring.
    var syncedClock: String? {
        guard let last = ring.lastSync else { return nil }
        return String(RingWording.lastSynced(last.at, battery: nil).dropFirst("Last synced ".count))
    }

    /// The app's expiry, only when it is close (2 days or less): otherwise it lives in the Ring tab.
    var expiryLine: String? {
        let status = AppExpiry.status(expiration: model.appExpiryDate)
        switch status {
        case .expired:
            return AppExpiry.message(status)
        case .worksUntil(_, let daysLeft):
            return daysLeft <= 2 ? AppExpiry.message(status) : nil
        case .noProfile:
            return nil
        }
    }

    @ViewBuilder var banners: some View {
        if let line = expiryLine {
            Banner(text: line, symbol: "clock.badge.exclamationmark")
        }
        if let problem = ring.syncProblemText {
            Banner(text: problem, symbol: "link")
        }
    }

    /// In place of a day's cards: a sync is running, or the read failed.
    func dayNotice(_ text: String, spinning: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            if spinning { ProgressView().controlSize(.small) }
            Text(text)
                .font(DashFont.body)
                .foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .dashCard()
        .accessibilityElement(children: .combine)
    }

    /// The band word under a hero ring ("No score" when there is none).
    static func heroBand(_ score: Int?) -> String {
        score == nil ? "No score" : Wording.band(score).rawValue
    }

    /// `live` is false for the previous day's dimmed copy while the chosen day is read: that copy never
    /// opens a sample-mode card.
    @ViewBuilder func dayCards(_ page: DayPage, today: String, proxy: ScrollViewProxy,
                               live: Bool = true) -> some View {
        let isToday = page.iso == today
        // Today's Activity is "In progress" until its steps were read at or after 21:00 (the time of the
        // read, not the clock now: a 19:35 snapshot seen at 22:30 is not the whole day). Trends uses the
        // same rule.
        let activityLabel = DashboardWording.scoreBand(
            page.activity.score,
            inProgress: DashboardWording.activityInProgress(day: page.iso, today: today, stepsReadAt: ring.stepsAsOf))
        // When today's steps were read, for today's Activity ("As of 07:42"); nil on a past day.
        let stepsAsOf = todaysStepsReadAt(page, today: today)
        // With "Check in before the score" on, today's page asks first and keeps its numbers covered until
        // an answer or Skip (CheckInFirst). The sample screen "checkin-first" shows that state.
        let demoCheckIn = ring.isDemo && model.demoScreen == "checkin-first"
        let waiting = checkInWaits(day: page.iso, isToday: isToday, demoCheckIn: demoCheckIn)
        VStack(alignment: .leading, spacing: sectionSpacing) {
            if isToday, waiting {
                MorningCheckInCard(day: page.iso, trends: dash.index?.trends ?? [],
                                   saves: live && !ring.isDemo, readsFile: !ring.isDemo, waiting: true,
                                   onAnswer: { noteCheckIn($0, day: page.iso) }, onSkip: { checkInSkippedDay = page.iso })
                    .id("checkin")
            }
            Group {
            // The clock is read again every minute, so today's page turns to its evening look at 18:00 while
            // it stays open (and on the first frame back from the background). A past day gets no clock.
            TimelineView(.everyMinute) { context in
            ScoreHero(heading: screenTitle,
                      scores: [
                          HeroScore(title: "Readiness", score: page.readiness.score, color: Metric.readiness,
                                    band: Self.heroBand(page.readiness.score)),
                          HeroScore(title: "Sleep", score: page.sleep.score, color: Metric.sleep,
                                    band: Self.heroBand(page.sleep.score)),
                          HeroScore(title: "Activity", score: page.activity.score, color: Metric.activity,
                                    band: activityLabel.muted ? activityLabel.text : Self.heroBand(page.activity.score),
                                    inProgress: activityLabel.muted,
                                    asOf: stepsAsOf.map { RingWording.hourMinute($0) },
                                    stepsSoFar: activityLabel.muted ? page.steps : nil),
                      ],
                      note: isToday && ring.phoneSummary?.note?.day == page.iso ? ring.phoneSummary?.note : nil,
                      vitals: page.stripVitals,
                      calibratingNights: page.calibrating ? page.nights : nil,
                      dayISO: page.iso,
                      trends: dash.index?.trends ?? [],
                      todayISO: today,
                      leadBlock: page.readiness,
                      demoExplainer: live ? demoExplainer : nil,
                      minuteOfDay: isToday ? DashboardDates.nowMinute(DashboardDates.fixedNow ?? context.date) : nil,
                      daySteps: page.steps)
            }
            if live, !ring.isDemo, let rev = dash.revisions[page.iso] {
                ScoreRevisionNoticeCard(revision: rev) {
                    shownRevision = rev
                }
            }
            if isToday, !waiting {
                // Near the top, folded to one line once answered (docs/SCORES.md "Morning check-in").
                MorningCheckInCard(day: page.iso, trends: dash.index?.trends ?? [],
                                   saves: live && !ring.isDemo, readsFile: !ring.isDemo,
                                   onAnswer: { noteCheckIn($0, day: page.iso) })
                    .id("checkin")
            }
            if live, isToday, !ring.isDemo {
                let now = DashboardDates.fixedNow ?? Date()
                let daysSinceSync: Int? = ring.lastSync.map { Int(now.timeIntervalSince($0.at) / 86_400) }
                let nudges = SmartNudgePolicy.evaluate(
                    nowMinute: DashboardDates.nowMinute(now),
                    wakeMinute: ring.wakeMinute,
                    batteryPercent: dash.index?.battery.lastPercent ?? ring.lastSync?.battery,
                    isCharging: dash.index?.battery.label.lowercased().contains("charg") == true,
                    hoursLeft: dash.index?.battery.hoursLeft,
                    daysSinceLastSync: daysSinceSync
                )
                ForEach(nudges) { nudge in
                    SmartNudgeRow(nudge: nudge)
                }
            }
            if let drift = page.drift { BodyDriftCard(drift: drift).id("drift") }
            // Under the scores every card is one line until tapped (FoldCard); sample mode shows them all.
            // Its one screenshot of the folded page is the sample screen "folded".
            let open = ring.isDemo && model.demoScreen != "folded"
            FoldCard(key: "Readiness", summary: CardFolding.scoreSummary(
                score: page.readiness.score, label: DashboardWording.scoreLabel(page.readiness.score)),
                     alwaysOpen: open) {
                ScoreDetailCard(title: "Readiness", block: page.readiness, color: Metric.readiness,
                                ink: Metric.readinessInk, label: DashboardWording.scoreLabel(page.readiness.score))
            }
            .id("Readiness")
            FoldCard(key: "Sleep", summary: CardFolding.scoreSummary(
                score: page.sleep.score, label: DashboardWording.scoreLabel(page.sleep.score)), alwaysOpen: open) {
                ScoreDetailCard(title: "Sleep", block: page.sleep, color: Metric.sleep, ink: Metric.sleepInk,
                                label: DashboardWording.scoreLabel(page.sleep.score))
            }
            .id("Sleep")
            FoldCard(key: "Activity", summary: CardFolding.scoreSummary(
                score: page.activity.score, label: activityLabel.text, inProgress: activityLabel.muted),
                     alwaysOpen: open) {
                ScoreDetailCard(title: "Activity", block: page.activity, color: Metric.activity,
                                ink: Metric.activityInk, label: activityLabel.text, inProgress: activityLabel.muted)
            }
            .id("Activity")
            // The Ring tab's wake-up time, for today's bedtime line only.
            FoldCard(key: "night", alwaysOpen: open) {
                LastNightCard(page: page, wakeMinute: isToday ? ring.wakeMinute : nil)
            }
            .id("night")
            FoldCard(key: "vitals", alwaysOpen: open) { VitalsCard(page: page, isToday: isToday) }.id("vitals")
            FoldCard(key: "activity", summary: CardFolding.stepsSummary(page.steps), alwaysOpen: open) {
                ActivityCard(page: page, isToday: isToday, stepsReadAt: stepsAsOf)
            }
            .id("activity")
            FoldCard(key: "day", alwaysOpen: open) {
                ThroughTheDayCard(page: page, onScrub: { scrubClock.at = Date() })
            }
            .id("day")
            FoldCard(key: "timeline", alwaysOpen: open) {
                DailyTimelineCard(page: page, readsTags: !ring.isDemo, onScrub: { scrubClock.at = Date() })
            }
            .id("timeline")
            // The card follows the clock, read again every minute: before the wake-up time, today's card is for
            // yesterday (an evening's tags tapped after midnight). Its day, its nights and whether last night is
            // in all come from that one moment, never from the day the day list was last read on, so a page
            // left open past midnight keeps its own day.
            FoldCard(key: "tags", alwaysOpen: open) {
                TimelineView(.everyMinute) { context in
                    let now = DashboardDates.fixedNow ?? context.date
                    let clockDay = DashboardDates.wallDay(now) ?? today
                    let tags = TagComparison.tagDay(page: page.iso, today: clockDay,
                                                    minuteOfDay: DashboardDates.nowMinute(now), wakeMinute: ring.wakeMinute)
                    DailyTagsCard(day: tags.day, note: tags.note, today: clockDay, lastNightIn: ring.lastNightIn(at: now),
                                  trends: dash.index?.trends ?? [], saves: live && !ring.isDemo, readsFile: !ring.isDemo)
                }
            }
            .id("tags")
            }
            .redacted(reason: waiting ? .placeholder : [])
            .allowsHitTesting(!waiting)
            .accessibilityHidden(waiting)
        }
    }

    /// When today's steps were last read from the ring, for today's page only, and only when that read
    /// was today (the Activity card's "As of" and its "not synced yet" shading).
    func todaysStepsReadAt(_ page: DayPage, today: String) -> Date? {
        guard let read = ring.stepsReadAt,
              DashboardWording.stepsAsOfShown(readDay: DashboardDates.wallDay(read), day: page.iso, today: today)
        else { return nil }
        return read
    }

    /// Shown only when both the phone and the Mac have scores: which one Today shows.
    @ViewBuilder var sourceMenu: some View {
        if ring.canCompare(macSummary: model.summary) {
            Menu {
                Picker("Show scores from", selection: Binding(get: { source },
                                                             set: { ring.preferredSource = $0 })) {
                    Label("This phone", systemImage: "iphone").tag(TodaySource.ring)
                    Label("Your Mac", systemImage: "desktopcomputer").tag(TodaySource.mac)
                }
            } label: {
                // Words, not a lone device glyph: it says where the scores come from, and the chevron
                // says it is a choice.
                HStack(spacing: 4) {
                    Image(systemName: source == .mac ? "desktopcomputer" : "iphone")
                        .accessibilityHidden(true)
                    Text(source == .mac ? "Your Mac" : "This phone")
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(Ink.secondary)
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Ink.primary)
            }
            .tint(Ink.primary)
            .accessibilityLabel("Show scores from")
            .accessibilityValue(source == .mac ? "Your Mac" : "This phone")
        }
    }

    // MARK: the Mac's summary

    /// "Today" when the Mac's summary is today's; otherwise its own day ("Yesterday", "Fri 13 Nov"), so
    /// an old summary never sits under a "Today" title.
    func macTitle(_ s: TodaySummary) -> String {
        guard Freshness.of(s) != .today else { return "Today" }
        return DashboardWording.dayTitle(s.day, today: String(WallClock.isoMinute(Date()).prefix(10)))
    }

    @ViewBuilder func macContent(_ s: TodaySummary, proxy: ScrollViewProxy) -> some View {
        let title = macTitle(s)
        PageHeader(title: title,
                   subtitle: "From your Mac" + (WallClock.clock(s.generatedAt).map { " · \($0)" } ?? ""),
                   updating: model.state == .loading)
        banners
        if let msg = Freshness.of(s).macNote(phoneHasData: ring.phoneHasData) {
            // The note asks the person to choose This phone: the banner's button does exactly that.
            Banner(text: msg, symbol: "clock", actionTitle: ring.phoneHasData ? "Show this phone's data" : nil,
                   action: { ring.preferredSource = .ring })
        }
        if case .problem(let text) = model.state {
            Banner(text: text, symbol: "exclamationmark.triangle")
        }
        summaryCards(s, heading: title, proxy: proxy)
            .privacyCover(privacyMode)
        if ring.phoneHasData {
            Text("The full dashboard (last night, readings, trends and battery) uses this phone's own ring data. Choose This phone from the menu at the top left to see it.")
                .font(.footnote)
                .foregroundStyle(Ink.secondary)
                .padding(.horizontal, 4)
        }
        footer(lastSync: s.lastSync.map { "Last ring sync \($0)" + (s.battery.percent.map { " · ring \($0)%" } ?? "") })
            .id("end")
    }

    /// The three scores, the note and the 7 days, from a today.json-shaped summary: the same hero as
    /// the phone's own dashboard, so both sources look the same.
    @ViewBuilder func summaryCards(_ s: TodaySummary, heading: String = "Today", proxy: ScrollViewProxy) -> some View {
        if let day = s.latest {
            // Judged at the moment the summary was written, not now: an Activity score the Mac wrote at
            // 08:02 is a morning's score ("In progress") even when it is read days later.
            let written = WallClock.clock(s.generatedAt) != nil ? String(s.generatedAt.prefix(10))
                                                                 : String(WallClock.isoMinute(Date()).prefix(10))
            let hour = WallClock.clock(s.generatedAt).flatMap { Int($0.prefix(2)) } ?? Int(DashboardDates.nowHour())
            let activityLabel = DashboardWording.scoreBand(day.activity, activityToday: day.date == written, hour: hour)
            ScoreHero(heading: heading,
                      scores: [
                          HeroScore(title: "Readiness", score: day.readiness, color: Metric.readiness,
                                    band: Self.heroBand(day.readiness)),
                          HeroScore(title: "Sleep", score: day.sleep, color: Metric.sleep,
                                    band: Self.heroBand(day.sleep)),
                          HeroScore(title: "Activity", score: day.activity, color: Metric.activity,
                                    band: activityLabel.muted ? activityLabel.text : Self.heroBand(day.activity),
                                    inProgress: activityLabel.muted),
                      ],
                      note: s.note)
            ScoreCard(title: "Readiness", score: day.readiness, ink: Metric.readinessInk,
                      label: Wording.band(day.readiness).rawValue, reason: day.insights.readiness,
                      footnote: day.calibrating ? "Still learning your 14-day average." : nil)
                .id("Readiness")
            ScoreCard(title: "Sleep", score: day.sleep, ink: Metric.sleepInk, label: Wording.band(day.sleep).rawValue,
                      reason: day.insights.sleep, footnote: sleepLine(day))
                .id("Sleep")
            ScoreCard(title: "Activity", score: day.activity, ink: Metric.activityInk, label: activityLabel.text,
                      reason: day.insights.activity, footnote: nil)
                .id("Activity")
        } else if let note = s.note {
            NoteCard(note: note)
        }
        WeekStrip(days: s.days)
    }

    func sleepLine(_ d: TodaySummary.Day) -> String? {
        guard let w = d.sleepWindow, w.count == 2,
              let a = WallClock.clock(w[0]), let b = WallClock.clock(w[1]) else { return nil }
        return "In bed \(a) to \(b)"
    }

    // MARK: nothing yet

    @ViewBuilder var noneContent: some View {
        PageHeader(title: "Today", subtitle: nil)
        banners
        if !model.hasFolder {
            // Set up with the ring, no Mac folder: nothing to fetch, only the ring to find or sync.
            dayNotice(ring.hasRing ? "No ring data yet. Keep the ring close to the phone and pull down to sync."
                                   : "No ring chosen yet. Open the Ring tab and tap Choose my ring.",
                      spinning: ring.isSyncing)
        } else if case .problem(let text) = model.state {
            Banner(text: text, symbol: "exclamationmark.triangle")
            Button("Choose the folder again") { picking = true }
                .buttonStyle(.bordered)
        } else {
            dayNotice("Getting your Mac's summary from iCloud…", spinning: true)
        }
    }

    func footer(lastSync: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let lastSync {
                Text(lastSync)
            }
            Text("Scores are simple documented estimates, not any ring maker's own. Sleep stages come from the ring.")
            Text(Wording.notMedical)
        }
        .font(.footnote)
        .foregroundStyle(Ink.secondary)
        .padding(.horizontal, 4)
        .padding(.top, Space.s)
        // Room below the last line, inside the view that "end" scrolls to, so the page always ends with
        // clear space above the floating tab bar.
        .padding(.bottom, Space.xl)
    }

    // MARK: sample mode

    /// Sample mode only: the explainer card a screenshot opens over the top of Today ("card-readiness",
    /// "card-hrv"). Always nil outside sample mode.
    var demoExplainer: Explainer? {
        guard model.isDemo else { return nil }
        switch model.demoScreen ?? "" {
        case "card-readiness": return .readiness
        case "card-hrv": return .hrv
        default: return nil
        }
    }

    /// Sample mode only: scroll to one part of Today for a screenshot.
    func demoScroll(_ proxy: ScrollViewProxy) async {
        guard model.isDemo, let screen = model.demoScreen,
              ["note", "scores", "folded", "drift", "night", "vitals", "activity", "activity-today", "day", "end"]
                  .contains(screen)
        else { return }
        for _ in 0..<30 where dash.page == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if screen == "activity" || screen == "day" {
            // A whole day: yesterday. This morning's today has only begun (the sample sync is at 07:42),
            // as it would on a real phone at that hour.
            let today = dash.page?.iso
            dash.move(-1, store: ring.dashboardStore)
            for _ in 0..<30 where dash.shownPage == nil || dash.shownPage?.iso == today {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        try? await Task.sleep(for: .milliseconds(400))
        switch screen {
        case "end": proxy.scrollTo("end", anchor: .bottom)
        // The score cards from the Readiness card down (the hero, now with the vitals strip, is too tall
        // to keep in view as well).
        case "scores", "folded": proxy.scrollTo("Readiness", anchor: .top)
        case "note": proxy.scrollTo("Sleep", anchor: .top)
        // Today so far: the steps "As of 07:42" (the sample sync) and 07:42 to 10:15 (this screen's sample
        // "now") shaded as not synced yet.
        case "activity-today": proxy.scrollTo("activity", anchor: .top)
        default: proxy.scrollTo(screen, anchor: .top)
        }
    }
}
