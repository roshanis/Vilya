import Charts
import RingDiaryCore
import RingKit
import SwiftUI

/// Detailed sheet for two-week Sleep balance, personal sleep need, body-clock rhythm,
/// unified Tonight's bedtime, 90-day personal recovery pattern, and check-ins vs. readings view
/// (docs/SLEEP.md "Two-week Sleep balance and chronobiology").
///
/// Display and local preference controls only: covered in Privacy mode (promise P2), never alters
/// Sleep, Readiness, or Activity scores, never uses alarm colours, and keeps all optional preferences
/// off/automatic by default (promise P4).
struct SleepDebtDetailSheet: View {
    let initialProfile: SleepDebtProfile
    let isToday: Bool
    let isSyncing: Bool
    let shortWindowNeedMinutes: Int?
    let tonightBedtime: TonightBedtime.Line?
    let readsCheckIns: Bool
    var recompute: ((Int?) async -> DashboardModel.SleepDebtUpdateResult)? = nil

    @State private var profile: SleepDebtProfile
    @State private var blindness: AdaptationBlindness? = nil
    @State private var recomputing = false
    @State private var pickerState: SleepNeedPickerState
    @State private var recomputeTask: Task<Void, Never>? = nil

    @AppStorage(DisplayPreferences.privacyModeKey) private var privacyMode = false
    @AppStorage(SleepDebtPreferences.customNeedKey) private var customNeedMinutes: Int = 0
    @AppStorage(SleepDebtPreferences.wordsOnlyKey) private var wordsOnly: Bool = false

    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 172
    @Environment(\.dismiss) private var dismiss

    init(profile: SleepDebtProfile,
         isToday: Bool = true,
         isSyncing: Bool = false,
         shortWindowNeedMinutes: Int? = nil,
         tonightBedtime: TonightBedtime.Line? = nil,
         readsCheckIns: Bool = false,
         recompute: ((Int?) async -> DashboardModel.SleepDebtUpdateResult)? = nil) {
        self.initialProfile = profile
        self.isToday = isToday
        self.isSyncing = isSyncing
        self.shortWindowNeedMinutes = shortWindowNeedMinutes
        self.tonightBedtime = tonightBedtime
        self.readsCheckIns = readsCheckIns
        self.recompute = recompute
        self._profile = State(initialValue: profile)
        let activeNeed = profile.need.customNeedMinutes ?? 0
        self._pickerState = State(initialValue: SleepNeedPickerState(displayedMinutes: activeNeed,
                                                                     persistedMinutes: activeNeed))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    summaryCard
                    ledgerChartCard
                    sleepNeedCard
                    bodyClockCard
                    if let recoverySummary = recoveryLine {
                        recoveryCard(recoverySummary)
                    }
                    if let divergence = blindness, divergence.detected {
                        adaptationCard(divergence)
                    }
                    honestyNote
                }
                .privacyCover(privacyMode)
                .padding(.vertical, Space.l)
            }
            .dashPage()
            .navigationTitle(SleepDebtWording.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Ink.primary)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Surface.page)
        .presentationCornerRadius(Radius.card)
        .onAppear {
            evaluateBlindness()
        }
        .onDisappear {
            recomputeTask?.cancel()
        }
        .onChange(of: privacyMode) { _, hidden in
            if hidden {
                blindness = nil
            } else {
                evaluateBlindness()
            }
        }
        .onChange(of: isSyncing) { wasSyncing, nowSyncing in
            if let pending = pickerState.retryTargetOnSyncChange(wasSyncing: wasSyncing, isSyncing: nowSyncing) {
                applyNeedSelection(pending)
            }
        }
        .onChange(of: initialProfile) { _, refreshed in
            if let pending = pickerState.handleProfileRefresh(customNeedMinutes: refreshed.need.customNeedMinutes,
                                                              isSyncing: isSyncing) {
                applyNeedSelection(pending)
            } else if pickerState.pendingMinutes == nil {
                profile = refreshed
                evaluateBlindness()
            }
        }
    }

    // MARK: - Target selection (sequenced requests, sync-completion retry, typed error state)

    private var pickerBinding: Binding<Int> {
        Binding(
            get: { pickerState.displayedMinutes },
            set: { newValue in
                guard newValue != pickerState.displayedMinutes else { return }
                applyNeedSelection(newValue)
            }
        )
    }

    private func applyNeedSelection(_ requested: Int) {
        recomputeTask?.cancel()
        let reqID = pickerState.beginRequest()
        guard let recompute else {
            pickerState.applyOutcome(requestID: reqID, requestedMinutes: requested, outcome: .updated)
            customNeedMinutes = pickerState.persistedMinutes
            recomputing = false
            return
        }
        let overrideMinutes = requested > 0 ? requested : nil
        recomputing = true
        recomputeTask = Task {
            let result = await recompute(overrideMinutes)
            guard !Task.isCancelled else { return }
            switch result {
            case .updated(let updated):
                guard pickerState.applyOutcome(requestID: reqID, requestedMinutes: requested, outcome: .updated) else {
                    return
                }
                profile = updated
                customNeedMinutes = pickerState.persistedMinutes
                evaluateBlindness()
                recomputing = false
            case .busy:
                guard pickerState.applyOutcome(requestID: reqID, requestedMinutes: requested, outcome: .busy) else {
                    return
                }
                recomputing = false
            case .failed:
                guard pickerState.applyOutcome(requestID: reqID, requestedMinutes: requested, outcome: .failed) else {
                    return
                }
                recomputing = false
            }
        }
    }

    // MARK: - Cards

    private var summaryCard: some View {
        let isManual = profile.need.source == .manualOverride
        return DashCard(title: "Two-week balance") {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(SleepDebtWording.headline(totalMinutes: profile.totalDebtMinutes,
                                               band: profile.band?.rawValue,
                                               wordsOnly: wordsOnly,
                                               needShiftMinutes: profile.need.needShiftMinutes,
                                               isManual: isManual))
                    .font(DashFont.statNumber)
                    .foregroundStyle(Metric.sleepInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(recomputing ? 0.6 : 1.0)

                if let shiftNote = SleepDebtWording.needShiftLine(shiftMinutes: profile.need.needShiftMinutes,
                                                                  isManual: isManual) {
                    Text(shiftNote)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let comp = profile.weekComparison {
                    Text(SleepDebtWording.weekComparisonLine(
                        weeksLower: comp.weeksWithLowerDebt,
                        weeksHigher: comp.weeksWithHigherDebt,
                        weeksCompared: comp.weeksCompared,
                        medianMinutes: comp.medianPastDebtMinutes,
                        wordsOnly: wordsOnly))
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let acute = profile.acuteMinutes, let chronic = profile.chronicMinutes {
                    Text(SleepDebtWording.breakdownLine(
                        acuteMinutes: acute,
                        chronicMinutes: chronic,
                        recoveryNights: profile.recoveryNightsEstimate ?? 0,
                        wordsOnly: wordsOnly))
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let reconcile = SleepDebtWording.targetReconciliationLine(
                    shortWindowNeed: shortWindowNeedMinutes,
                    twoWeekNeed: profile.need.needMinutes,
                    isManual: isManual) {
                    ChartCaption(reconcile)
                }

                ChartCaption(SleepDebtWording.methodLine(
                    recordedNights: profile.recordedNights,
                    needMinutes: profile.need.needMinutes,
                    isManual: isManual,
                    driftProtected: profile.need.baselineDriftProtected,
                    priorNights: profile.need.priorNightsCount))
            }
        }
    }

    private var ledgerChartCard: some View {
        let entries = profile.ledger
        let labels = entries.map { DashboardWording.shortDate($0.day.iso) }
        let needHours = Double(profile.need.needMinutes) / 60.0
        let barHours = entries.compactMap { $0.inBedMinutes.map { Double($0) / 60.0 } }
        let domain = niceDomain(barHours + [needHours, 4.0], minSpan: 4.0, step: 2.0)
        let ticks = threeTicks(domain)

        return DashCard(title: "Last 14 nights") {
            VStack(alignment: .leading, spacing: Space.s) {
                Chart {
                    ForEach(entries) { entry in
                        let label = DashboardWording.shortDate(entry.day.iso)
                        if let mins = entry.inBedMinutes {
                            BarMark(
                                x: .value("Night", label),
                                y: .value("Hours", Double(mins) / 60.0)
                            )
                            .foregroundStyle(entry.isRecentWeek ? Metric.sleep : Metric.sleep.opacity(0.45))
                            .cornerRadius(Radius.mark)
                        }
                    }
                    RuleMark(y: .value("Target", needHours))
                        .foregroundStyle(Ink.secondary.opacity(0.65))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                }
                .chartXScale(domain: labels)
                .chartYScale(domain: domain)
                .chartYAxis {
                    dashYAxis(ticks) { hours in
                        "\(DashboardWording.number(hours, decimals: 0)) h"
                    }
                }
                .chartXAxis { dayAxis(labels) }
                .frame(height: chartHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Last 14 nights in bed against your sleep need target")
                .accessibilityValue(ledgerSpokenSummary)

                ChartCaption(ledgerCaption)
            }
        }
    }

    private var sleepNeedCard: some View {
        DashCard(title: "Your sleep need") {
            VStack(alignment: .leading, spacing: Space.m) {
                ValueRow("Estimated from history",
                         value: DashboardWording.shortDuration(profile.need.automaticNeedMinutes))

                if let gap = profile.need.freeDayGapMinutes,
                   let gapLine = SleepDebtWording.freeDayGapLine(gapMinutes: gap) {
                    Text(gapLine)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Hairline()

                LabeledContent {
                    Picker(SleepDebtWording.needPickerTitle, selection: pickerBinding) {
                        Text(SleepDebtWording.automaticLabel).tag(0)
                        ForEach(SleepDebtPreferences.customChoices, id: \.self) { mins in
                            Text(DashboardWording.shortDuration(mins)).tag(mins)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Ink.primary)
                } label: {
                    Text(SleepDebtWording.needPickerTitle)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                }

                if pickerState.syncBusy {
                    ChartCaption(SleepDebtWording.syncBusyLine)
                } else if pickerState.updateFailed {
                    ChartCaption(SleepDebtWording.updateFailedLine)
                }

                Hairline()

                Toggle(isOn: $wordsOnly) {
                    Text(SleepDebtWording.wordsOnlyTitle)
                        .font(DashFont.body)
                        .foregroundStyle(Ink.primary)
                }
                .tint(Metric.sleep)
            }
        }
    }

    private var bodyClockCard: some View {
        let hasBedtime = isToday && tonightBedtime != nil
        return DashCard(title: hasBedtime ? "Body clock and tonight's bedtime" : "Body clock") {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(SleepDebtWording.circadianLine(
                    bioMidpoint: profile.circadian.biologicalMidpointMinute,
                    usesMovement: profile.circadian.l5MidpointMinute != nil,
                    usesHeartRate: profile.circadian.hrNadirMidpointMinute != nil,
                    socialJetlag: profile.circadian.socialJetlagMinutes,
                    lastShift: profile.circadian.lastNightShiftMinutes))
                    .font(DashFont.body)
                    .foregroundStyle(Ink.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if isToday, let bedtime = tonightBedtime {
                    Hairline()
                    ValueRow(TonightBedtime.title, value: bedtime.value)
                    ChartCaption(bedtime.caption)
                }
            }
        }
    }

    private func recoveryCard(_ summary: String) -> some View {
        DashCard(title: "Your recovery pattern") {
            Text(summary)
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func adaptationCard(_ divergence: AdaptationBlindness) -> some View {
        DashCard(title: "Check-ins vs. overnight readings") {
            Text(SleepDebtWording.adaptationBlindnessLine(
                positiveCheckIns: divergence.positiveCheckIns,
                recentCheckIns: divergence.recentCheckIns,
                hrvDeltaPct: divergence.hrvDeltaPct,
                rhrDeltaBpm: divergence.rhrDeltaBpm,
                nadirDelayMinutes: divergence.nadirDelayMinutes))
                .font(DashFont.body)
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var honestyNote: some View {
        Text(SleepDebtWording.honestyFooter)
            .font(DashFont.caption)
            .foregroundStyle(Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.xs)
    }

    // MARK: - Derived wording & check-in evaluation

    private var recoveryLine: String? {
        SleepDebtWording.recoveryProfileLine(
            hrvDeltaPct: profile.recoveryProfile.hrvDeltaPct,
            rhrDeltaBpm: profile.recoveryProfile.rhrDeltaBpm,
            typicalRecoveryNights: profile.recoveryProfile.typicalRecoveryNights,
            driver: profile.recoveryProfile.primaryDriver.rawValue)
    }

    private var ledgerCaption: String {
        if wordsOnly {
            return "Darker bars: last 7 nights (full weight). Lighter bars: nights 8 to 14 (half weight). Dashed line: your target. Missing nights stay blank."
        }
        let target = DashboardWording.shortDuration(profile.need.needMinutes)
        return "Darker bars: last 7 nights (full weight). Lighter bars: nights 8 to 14 (half weight). Dashed line: \(target) target. Missing nights stay blank."
    }

    private var ledgerSpokenSummary: String {
        let head = SleepDebtWording.headline(totalMinutes: profile.totalDebtMinutes,
                                             band: profile.band?.rawValue,
                                             wordsOnly: wordsOnly,
                                             needShiftMinutes: profile.need.needShiftMinutes,
                                             isManual: profile.need.source == .manualOverride)
        return "\(profile.recordedNights) of 14 nights recorded. \(head)."
    }

    private func evaluateBlindness() {
        guard !privacyMode, readsCheckIns, let log = MorningCheckInStore.read().shownLog else {
            blindness = nil
            return
        }
        var scores: [Int] = []
        for offset in 0..<5 {
            guard let day = profile.day.adding(days: -offset),
                  let feeling = log.feeling(on: day.iso) else { continue }
            scores.append(Self.feelingScore(feeling))
        }
        blindness = SleepDebtModel.checkAdaptationBlindness(profile: profile, recentFeelingScores: scores)
    }

    private static func feelingScore(_ feeling: MorningFeeling) -> Int {
        switch feeling {
        case .low: return 1
        case .okay: return 2
        case .good: return 3
        case .great: return 4
        }
    }
}
