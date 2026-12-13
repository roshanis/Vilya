import Foundation
import RingDiaryCore
import RingKit
import UIKit

/// The Apple on-device note: the Ring tab's switch (off until the phone's owner turns it on), today's
/// tries, and the one call to `AppleNoteWriter` at a time. The rules are `AppleNoteState` (RingDiaryCore);
/// this class only reads the inputs on the main actor and acts on the decision. Everything stays on this
/// phone: the switch and today's tries are in the app's own settings, and the model runs on the phone.
/// Never in sample mode, never in the background, and never while another try runs.
@MainActor
final class AppleNoteModel: ObservableObject {
    static let shared = AppleNoteModel()

    private enum Key {
        static let on = "appleNote.on"
        static let state = "appleNote.state"
    }

    private let defaults = UserDefaults.standard
    @Published private(set) var switchOn: Bool
    @Published private(set) var state: AppleNoteState
    @Published private(set) var inFlight = false
    @Published private(set) var availability: AppleModelAvailability
    /// The day of the last facts seen, for the status line.
    private var lastDay: String?

    private init() {
        switchOn = defaults.bool(forKey: Key.on)
        if let data = defaults.data(forKey: Key.state),
           let saved = try? JSONDecoder().decode(AppleNoteState.self, from: data) {
            state = saved
        } else {
            state = AppleNoteState()
        }
        availability = AppleNoteWriter.availability()
    }

    /// The status line under the switch, or nil.
    var statusLine: String? {
        AppleNoteTexts.status(availability: availability, switchOn: switchOn,
                              lastReason: lastDay.flatMap { state.lastReason(day: $0) })
    }

    /// Whether the switch may be turned on: only where the model can run.
    var mayTurnOn: Bool { availability == .available }

    func refreshAvailability() {
        let now = AppleNoteWriter.availability()
        if now != availability { availability = now }
    }

    func setSwitch(_ on: Bool) {
        switchOn = on
        defaults.set(on, forKey: Key.on)
        RingSyncModel.shared.applyAppleNote()
        Task { await RingSyncModel.shared.refreshPhoneSummary() }
    }

    /// The note Today shows for `today`.
    func shownNote(_ today: AppleNoteToday) -> TodaySummary.Note {
        state.shown(today, switchOn: switchOn)
    }

    /// Called after every read of the phone's summary. Asks the model when the rules say so.
    func evaluate(today: AppleNoteToday?, bundle: NoteBundle?, sampleMode: Bool) {
        refreshAvailability()
        if let day = today?.day { lastDay = day }
        let decision = state.decide(switchOn: switchOn, sampleMode: sampleMode,
                                    onScreen: UIApplication.shared.applicationState == .active,
                                    inFlight: inFlight, modelReady: availability == .available, today: today)
        guard decision == .word, let today, let bundle else { return }
        let payload = NoteWording.payload(bundle.facts)
        guard NoteWording.checkPayload(payload) else {
            record(AppleNoteTry(facts: today.facts, values: today.values, reason: "internal_error"), day: today.day)
            return
        }
        inFlight = true
        Task { @MainActor in
            let attempt = await AppleNoteWriter.word(bundle: bundle, payload: payload, facts: today.facts,
                                                     values: today.values)
            self.inFlight = false
            self.record(attempt, day: today.day)
        }
    }

    private func record(_ attempt: AppleNoteTry, day: String) {
        state = state.recording(attempt, day: day)
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Key.state) }
        RingSyncModel.shared.applyAppleNote()
    }
}
