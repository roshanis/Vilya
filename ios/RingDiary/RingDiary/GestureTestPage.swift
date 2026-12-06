#if RING_GESTURE_TEST
import Foundation
import RingDiaryCore
import RingKit
import RingSync
import SwiftUI

/// Test builds only (the build flag RING_GESTURE_TEST): the gesture test page, reached from the Ring tab.
/// One fixed button runs RingSync's `GestureTestRun` through RingSyncModel: the battery read, then the
/// gesture setting read `3B 01 01`, sent only when the battery is above 10 % and off the charger. Nothing
/// else is sent and nothing on the ring changes. The page shows each packet the test recorded as hex with
/// its time, and a reading of the gesture reply only as a guess. No byte can be typed in. Leaving the
/// page, or the app no longer being active, stops a test that is running.
struct GestureTestPage: View {
    @EnvironmentObject var ring: RingSyncModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var result: GestureTestResult? = nil
    @State private var logExists = GestureTestLog.exists()

    private var state: GestureTestState {
        GestureTestState.current(hasRing: ring.hasRing, lock: ring.linkLock,
                                 last: result.flatMap { GestureTestPage.outcome($0.end) })
    }

    var body: some View {
        List {
            Section {
                Text(GestureTestWording.about)
                Text(GestureTestWording.status(state))
                    .foregroundStyle(Ink.secondary)
                Button {
                    start()
                } label: {
                    Label(GestureTestWording.button, systemImage: "hand.wave")
                }
                .disabled(!state.canStart)
                if state == .asking {
                    Button(GestureTestWording.stop, role: .cancel) {
                        ring.cancelGestureTest()
                    }
                }
            }
            .listRowBackground(Surface.card)

            if let result {
                Section {
                    if let battery = result.battery {
                        Text(GestureTestWording.battery(percent: battery.percent, charging: battery.charging))
                    }
                    ForEach(Array(result.packets.enumerated()), id: \.offset) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(GestureTestWording.packetLabel(sent: item.element.direction == .sent,
                                                                time: GestureTestPage.clock(item.element.time)))
                                .font(.footnote)
                                .foregroundStyle(Ink.secondary)
                            Text(GestureTestWording.hex(item.element.bytes))
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text(GestureTestWording.repliesHeader).foregroundStyle(Ink.secondary)
                }
                .listRowBackground(Surface.card)

                if let reply = result.gestureReply, let guess = GestureTestWording.guess(reply) {
                    Section {
                        Text(guess)
                    } header: {
                        Text(GestureTestWording.readingHeader).foregroundStyle(Ink.secondary)
                    }
                    .listRowBackground(Surface.card)
                }
            }

            Section {
                Button(GestureTestWording.deleteLog, role: .destructive) {
                    GestureTestLog.delete()
                    logExists = GestureTestLog.exists()
                }
                .disabled(!logExists)
            } footer: {
                Text(GestureTestWording.logFooter).foregroundStyle(Ink.secondary)
            }
            .listRowBackground(Surface.card)
        }
        .scrollContentBackground(.hidden)
        .background(Surface.page)
        .navigationTitle(GestureTestWording.title)
        .onDisappear {
            ring.cancelGestureTest()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { ring.cancelGestureTest() }
        }
    }

    private func start() {
        Task {
            if let outcome = await ring.runGestureTest() {
                result = outcome
            }
            logExists = GestureTestLog.exists()
        }
    }

    /// "21:40:05": the time of a packet on the phone's wall clock, 24-hour.
    static func clock(_ time: WallSecond) -> String {
        String(time.iso.suffix(8))
    }

    /// The run's ending in the page's terms. Nil only for a run that did not start because another was going.
    static func outcome(_ end: GestureTestEnd) -> GestureTestOutcome? {
        switch end {
        case .finished: return .finished
        case .notReached: return .stopped(.notReached, nil)
        case .batteryNotReady(let reading):
            // A reading outside the range or on the charger, or a reply that is not a battery level.
            return .stopped(reading == nil ? .batteryUnreadable : .batteryOutOfRange, .battery)
        case .refused(let step, _): return .stopped(.notAllowed, read(step))
        case .writeFailed(let step): return .stopped(.writeFailed, read(step))
        case .errorReply(let step, _): return .stopped(.errorReply, read(step))
        case .noReply(let step): return .stopped(.noReply, read(step))
        case .linkDropped(let step): return .stopped(.linkDropped, read(step))
        case .cancelled: return .stopped(.cancelled, nil)
        case .alreadyRunning: return nil
        }
    }

    static func read(_ step: GestureTestStep) -> GestureTestRead {
        switch step {
        case .battery: return .battery
        case .gestureSetting: return .gestureSetting
        }
    }
}

/// The test log, `Library/Application Support/Ring/gesture-test.log`, next to the phone's ring.db: one
/// line for each packet the test sent, and each it read from the ring before it stopped, with its time
/// (`GestureTestResult.logLines`). Nothing else is written to it. Test builds only; the page deletes it.
enum GestureTestLog {
    static func url() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("Ring", isDirectory: true).appendingPathComponent("gesture-test.log")
    }

    /// Adds the lines at the end of the log.
    static func append(_ lines: [String]) {
        guard !lines.isEmpty, let url = url() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let text = old + lines.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func exists() -> Bool {
        guard let url = url() else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func delete() {
        guard let url = url() else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
#endif
