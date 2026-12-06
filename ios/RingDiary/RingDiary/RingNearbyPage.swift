import RingDiaryCore
import SwiftUI
import UIKit

/// Ring nearby (Ring tab > Ring nearby; the Ring nearby design, 5.7 to 5.9). At the top, what it does and
/// what it can't do. Then one line says whether this iPhone is connected to the chosen ring now: it only
/// asks iOS (`RingSyncModel.nearbyRange`), on appear and every 3 s while no session runs, the app is in front
/// and it is not sample mode. Start looking runs one session through the model (`startNearby`): the phone
/// reads the strength of the ring's signal on its own side, about once a second for up to 3 minutes, and the
/// page shows Closer, Further or About the same with an arrow and a five-step bar. Roshi Ring sends no
/// command to the ring for it. The words come from RingDiaryCore's `NearbyWording`, the meter from the
/// model's `NearbyMeter`. Leaving the page, or the app no longer being active, stops a session.
struct RingNearbyPage: View {
    @EnvironmentObject var ring: RingSyncModel
    @Environment(\.scenePhase) private var scenePhase
    /// The "connected now" line as last asked.
    @State private var range: NearbyRange = .unknown

    private var sampleMode: Bool { ring.isDemo }
    /// A session runs.
    private var sessionRuns: Bool { ring.nearbyRun != nil }
    /// The line is asked again only while no session runs, the scene is active and not in sample mode.
    private var polls: Bool { !sessionRuns && scenePhase == .active && !sampleMode }
    /// The line shown at the top: in sample mode, that Ring nearby needs the person's own ring.
    private var connectedLine: String { sampleMode ? NearbyWording.sampleMode : NearbyWording.line(for: range) }

    var body: some View {
        List {
            Section {
                Text(NearbyWording.about)
                Text(NearbyWording.limits)
                    .foregroundStyle(Ink.secondary)
            }
            .font(DashFont.body)
            .listRowBackground(Surface.card)

            Section {
                if !sessionRuns {
                    Label {
                        Text(connectedLine).foregroundStyle(Ink.primary)
                    } icon: {
                        Image(systemName: Self.symbol(sampleMode ? nil : range))
                            .foregroundStyle(Self.tint(sampleMode ? nil : range))
                    }
                }
                NearbySessionRows(range: $range, connectedLine: connectedLine)
            }
            .listRowBackground(Surface.card)
        }
        .scrollContentBackground(.hidden)
        .background(Surface.page)
        .navigationTitle(NearbyWording.title)
        .task(id: polls) {
            guard polls else { return }
            while !Task.isCancelled {
                range = ring.nearbyRange()
                try? await Task.sleep(for: .seconds(NearbyPolicy.rangePollSeconds))
            }
        }
        .onAppear {
            ring.forgetLastNearbyEnd()
        }
        .onChange(of: ring.nearbyMeter.eventCount) { old, new in
            // One haptic and one announcement for each event the meter let through.
            guard new > old, let event = ring.nearbyMeter.event else { return }
            NearbyMeterView.play(event)
        }
        .onDisappear {
            ring.cancelNearby()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { ring.cancelNearby() }
        }
    }

    /// The symbol next to the "connected now" line (nil: sample mode). The words carry the meaning.
    static func symbol(_ range: NearbyRange?) -> String {
        switch range {
        case .inRange?: return "checkmark.circle.fill"
        case .notInRange?: return "circle.dashed"
        case .unknown?: return "ellipsis.circle"
        case .off?, .allowedNot?: return "exclamationmark.circle.fill"
        case nil: return "info.circle"
        }
    }

    static func tint(_ range: NearbyRange?) -> Color {
        switch range {
        case .inRange?: return Status.good
        case .off?, .allowedNot?: return Status.fair
        case .notInRange?, .unknown?, nil: return Ink.secondary
        }
    }
}

// MARK: - Ring nearby, the meter
//
// Everything from here to the end of the file is the session part of the page: Start looking or Look again
// with the line that says why it can't start, the meter while a session runs, Stop, and the line after a
// session.

/// Start looking (or Look again) and the lines around it, or, while a session runs, the meter and Stop.
struct NearbySessionRows: View {
    @EnvironmentObject var ring: RingSyncModel
    /// The "connected now" state the page last saw (asked again at once after every tap), and the line it
    /// shows for it.
    @Binding var range: NearbyRange
    let connectedLine: String

    var body: some View {
        if ring.nearbyRun != nil {
            if ring.nearbyMeter.readings == 0 {
                HStack(spacing: Space.s) {
                    ProgressView()
                    Text(NearbyWording.connecting).foregroundStyle(Ink.secondary)
                }
            } else {
                NearbyMeterView(meter: ring.nearbyMeter, startedAt: ring.nearbyStartedAt ?? Date())
            }
            Button(role: .cancel) {
                ring.cancelNearby()
            } label: {
                Text(NearbyWording.stop)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else {
            let refusal = ring.nearbyRefusal(range: range)
            let canStart = refusal == nil && !ring.exclusiveLinkUse
            Button {
                Task {
                    // Whatever the tap gave (a session that ended, or none because the state changed since
                    // the last poll), ask again now, so the lines and the button say how things stand.
                    _ = await ring.startNearby()
                    range = ring.nearbyRange()
                }
            } label: {
                Label(lookedBefore ? NearbyWording.again : NearbyWording.start, systemImage: "wave.3.right")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(canStart ? Ink.onProminent : Ink.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Surface.prominent)
            .controlSize(.large)
            .disabled(!canStart)
            // Why it can't start, unless the line above already says it.
            if let refusal, refusal != connectedLine {
                Text(refusal)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
            if let result = resultLine, result != refusal, result != connectedLine {
                Text(result).foregroundStyle(Ink.primary)
            }
        }
    }

    /// A session ran since the page opened: the button says Look again.
    private var lookedBefore: Bool { ring.lastNearbyEnd != nil }

    /// The line after the last session, only while it is still true. An ending that only says how things
    /// stand (iOS not holding the ring, Bluetooth off or not allowed) shows no line of its own: the
    /// "connected now" line above says how they stand now. "Can't read the signal" says the phone is
    /// connected, so it shows only while it still is. Why a tap started none is the refusal line above,
    /// worked out from the current state at every redraw, never kept.
    private var resultLine: String? {
        guard let end = ring.lastNearbyEnd else { return nil }
        switch end {
        case .notHeld, .bluetoothOff, .bluetoothNotAllowed: return nil
        case .signalUnreadable where range != .inRange: return nil
        default: return NearbyWording.line(for: end)
        }
    }
}

/// The meter: the big word with its arrow and the five-step bar, one VoiceOver element ("Signal", with the
/// meter's value), then a hint and the time left (display only; the run keeps its own time).
struct NearbyMeterView: View {
    let meter: NearbyMeter
    let startedAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                    Image(systemName: Self.arrow(meter.state))
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(Self.tint(meter.state))
                        .accessibilityHidden(true)
                    Text(meter.word)
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(Ink.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                NearbySignalBar(bars: meter.bars)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(NearbyWording.signalLabel)
            .accessibilityValue(meter.voiceOverValue)
            if meter.state == .steady {
                Text(NearbyWording.hintSteady)
                    .font(.footnote)
                    .foregroundStyle(Ink.secondary)
            }
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let elapsed = Int(context.date.timeIntervalSince(startedAt).rounded(.down))
                Text(NearbyWording.timeLeft(seconds: NearbyPolicy.sessionSeconds - elapsed))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Ink.secondary)
            }
        }
        .padding(.vertical, Space.s)
    }

    /// Up for Closer, down for Further, a level line for About the same; the word never depends on colour.
    static func arrow(_ state: SignalState) -> String {
        switch state {
        case .closer: return "arrow.up"
        case .further: return "arrow.down"
        case .steady: return "minus"
        case .starting, .waiting: return "ellipsis"
        }
    }

    static func tint(_ state: SignalState) -> Color {
        switch state {
        case .closer: return Status.good
        case .further: return Status.fair
        case .steady, .starting, .waiting: return Ink.secondary
        }
    }

    /// One event let through: a tap in the hand (medium for Closer, light for Further) and, with VoiceOver
    /// on, the word read out. About the same plays nothing.
    static func play(_ event: SignalEvent) {
        UIImpactFeedbackGenerator(style: event == .closer ? .medium : .light).impactOccurred()
        AccessibilityNotification.Announcement(event == .closer ? NearbyWording.closer : NearbyWording.further).post()
    }
}

/// Five bars for the signal's strength (1 to 5 filled; none without a level). A strength, not a distance.
struct NearbySignalBar: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: Space.xs) {
            ForEach(1...5, id: \.self) { step in
                RoundedRectangle(cornerRadius: Radius.mark, style: .continuous)
                    .fill(step <= bars ? Ink.primary : Surface.track)
                    .frame(width: 10, height: CGFloat(6 + step * 5))
            }
        }
    }
}
