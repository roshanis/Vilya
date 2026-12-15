import RingDiaryCore
import RingKit
import SwiftUI

// The short cards the four moments put first on today's page (TodayMoment): steps against the person's own
// pace in the day, the day's recap, tonight's bedtime and the ring's battery in the evening, and the dim
// night page. They show numbers the page already has; nothing here is stored or scored.

/// Today's steps against the same hours of the 14 days before (`StepPaceComparison`), through the last
/// whole hour before the steps were read, as the Activity card counts it. Nil on a past day, before 07:00's
/// read, after 22:00, or with fewer than 3 days to compare with.
func stepPace(page: DayPage, stepsReadAt: Date?) -> StepPaceSummary? {
    guard let hourly = page.hourly, let history = page.stepHistory, let read = stepsReadAt,
          let readAt = WallMinute(instant: read, timeZone: .current), readAt.ringDay.iso == page.iso
    else { return nil }
    return StepPaceComparison.compute(todayISO: page.iso, todayHourly: hourly, throughHour: readAt.hour - 1,
                                      history: history)
}

/// The big number at the top of a moment card, with its small capital label above it.
private struct MomentNumber: View {
    let label: String
    let value: String
    var ink: Color = Ink.primary

    var body: some View {
        VStack(spacing: Space.xs) {
            Text(label.uppercased())
                .font(DashFont.caption)
                .tracking(1.5)
                .foregroundStyle(Ink.secondary)
            Text(value)
                .font(DashFont.leadNumber)
                .foregroundStyle(ink)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Two small figures side by side under a moment card's number.
private struct MomentPair: View {
    let left: (value: String, label: String)
    let right: (value: String, label: String)?

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Surface.hairline)
            HStack(spacing: 0) {
                figure(left)
                if let right {
                    Divider().overlay(Surface.hairline)
                    figure(right)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Space.m)
        }
    }

    private func figure(_ f: (value: String, label: String)) -> some View {
        VStack(spacing: 2) {
            Text(f.value).font(DashFont.statNumber).foregroundStyle(Ink.primary)
            Text(f.label).font(DashFont.caption).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The pill under a moment number: "Compared with you: 600 ahead of your usual by 14:00".
private struct MomentPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(DashFont.body)
            .foregroundStyle(Ink.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .background(Surface.band, in: Capsule())
    }
}

/// Day: "Steps so far", the person's own pace for this hour, where the day is heading.
struct StepsNowCard: View {
    let page: DayPage
    let stepsReadAt: Date?

    var body: some View {
        let pace = stepPace(page: page, stepsReadAt: stepsReadAt)
        VStack(spacing: Space.m) {
            MomentNumber(label: TodayMoment.stepsNowTitle, value: Wording.steps(page.steps ?? 0) ?? "0",
                         ink: Metric.activityInk)
            if let pace {
                MomentPill(text: TodayMoment.paceLine(delta: pace.delta, throughHour: pace.throughHour))
                Text(TodayMoment.trackLine(projected: pace.projectedTotal))
                    .font(DashFont.caption).foregroundStyle(Ink.secondary)
            } else if stepsReadAt != nil {
                Text(TodayMoment.noPaceYet).font(DashFont.caption).foregroundStyle(Ink.secondary)
                    .multilineTextAlignment(.center)
            }
            if let read = stepsReadAt {
                Text("Steps read at \(RingWording.hourMinute(read))")
                    .font(DashFont.caption).foregroundStyle(Ink.secondary)
            }
            if let hours = page.activeHours {
                MomentPair(left: ("\(hours)", "hours with movement"), right: nil)
            }
        }
        .frame(maxWidth: .infinity)
        .dashCard()
        .id("stepsNow")
    }
}

/// Evening: the day's steps, hours with movement and Activity.
struct YourDayCard: View {
    let page: DayPage
    let stepsReadAt: Date?
    /// "In progress" while today's steps were last read before 21:00 (`DashboardWording.activityInProgress`).
    let activityInProgress: Bool

    var body: some View {
        let pace = stepPace(page: page, stepsReadAt: stepsReadAt)
        VStack(spacing: Space.m) {
            MomentNumber(label: TodayMoment.yourDayTitle, value: Wording.steps(page.steps ?? 0) ?? "0")
            Text(page.steps == 1 ? "step" : "steps").font(DashFont.body).foregroundStyle(Ink.secondary)
                .padding(.top, -Space.s)
            if let pace {
                MomentPill(text: TodayMoment.paceLine(delta: pace.delta, throughHour: pace.throughHour))
            }
            let activity: (value: String, label: String)? = {
                if activityInProgress { return ("…", "Activity, in progress") }
                return page.activity.score.map { ("\($0)", "Activity") }
            }()
            MomentPair(left: (page.activeHours.map { "\($0)" } ?? "–", "hours with movement"), right: activity)
        }
        .frame(maxWidth: .infinity)
        .dashCard()
        .id("yourDay")
    }
}

/// Evening: "Lights out by 23:00", the Last night card's own "Tonight's bedtime" line put first. Not shown
/// when that line is not (too few nights, or another line on the page already speaks of bedtime).
struct LightsOutCard: View {
    let line: TonightBedtime.Line
    let minuteOfDay: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(TodayMoment.tonightTitle).font(DashFont.moduleTitle).foregroundStyle(Ink.primary)
                Spacer()
                if let gap = TodayMoment.until(line.minute, from: minuteOfDay) {
                    Text(gap).font(DashFont.caption).foregroundStyle(Ink.secondary)
                }
            }
            Text(TodayMoment.lightsOut(line.value))
                .font(DashFont.heroNumber)
                .foregroundStyle(Ink.primary)
            Text(line.caption).font(DashFont.caption).foregroundStyle(Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dashCard()
        .accessibilityElement(children: .combine)
        .id("lightsOut")
    }
}

/// Evening: one line on the ring's battery for tonight.
struct TonightBatteryRow: View {
    let line: String

    var body: some View {
        HStack {
            Text(TodayMoment.batteryTitle).font(DashFont.body).foregroundStyle(Ink.primary)
            Spacer(minLength: Space.s)
            Text(line).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary)
        }
        .dashCard()
        .accessibilityElement(children: .combine)
        .id("battery")
    }
}

/// Day and evening: the morning's scores as one line that opens the score card in place.
struct MorningScoresRow: View {
    let line: String?
    @Binding var open: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.25)) { open = true }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(TodayMoment.morningTitle).font(DashFont.body.weight(.semibold)).foregroundStyle(Ink.primary)
                Spacer(minLength: Space.s)
                if let line {
                    Text(line).font(DashFont.body.monospacedDigit()).foregroundStyle(Ink.secondary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(Ink.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dashCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([TodayMoment.morningTitle, line, "folded"].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(CardFolding.openHint)
        .accessibilityAddTraits(.isButton)
    }
}

/// Night: a dim amber page with no scores and no charts. "Show today's numbers" opens the page.
struct NightPageCard: View {
    let wakeMinute: Int
    let minuteOfDay: Int
    let batteryLine: String?
    let onShow: () -> Void

    static let amber = Color(red: 0.85, green: 0.63, blue: 0.40)
    static let amberDim = Color(red: 0.60, green: 0.48, blue: 0.33)
    static let ground = Color(red: 0.02, green: 0.03, blue: 0.024)

    var body: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "moon.fill")
                .font(.system(size: 56))
                .foregroundStyle(Self.amber)
                .padding(.top, Space.xxl)
                .accessibilityHidden(true)
            Text(TodayMoment.nightTitle)
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .foregroundStyle(Self.amber)
            Text(TodayMoment.nightLine)
                .font(DashFont.body)
                .foregroundStyle(Self.amberDim)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(TodayMoment.wakeTitle, TodayMoment.wakeLine(wakeMinute: wakeMinute, now: minuteOfDay))
                if let batteryLine { row(TodayMoment.batteryTitle, batteryLine) }
            }
            .padding(.top, Space.l)
            Button(action: onShow) {
                Text(TodayMoment.showNumbers)
                    .font(DashFont.body)
                    .foregroundStyle(Self.amberDim)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, Space.xxl)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, minHeight: 520)
        .background(Self.ground, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .environment(\.colorScheme, .dark)
        .id("nightPage")
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(Self.amberDim.opacity(0.3))
            HStack {
                Text(title).foregroundStyle(Self.amberDim)
                Spacer()
                Text(value).fontWeight(.semibold).foregroundStyle(Self.amber).monospacedDigit()
            }
            .font(DashFont.body)
            .padding(.vertical, Space.m)
            .accessibilityElement(children: .combine)
        }
    }
}
