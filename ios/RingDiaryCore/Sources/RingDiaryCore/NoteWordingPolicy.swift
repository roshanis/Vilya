import Foundation

// When the phone asks Claude to word the morning note (the morning note spec, section 3.5), and when
// the switch-on test may run (section 3.9). Pure: the app reads every input on the main actor, with no
// `await` between deciding and recording the send, and acts on the decision.

/// Why nothing is done yet. A wait writes nothing: the same rules run again at the next open or sync.
public enum NoteWait: Equatable, Sendable {
    case off, sampleMode, notOnScreen, syncRunning, inFlight, doneToday, tooSoon, outsideHours,
         noMorningSync, stepsNotRead, nightNotHere, nightNotSettled
}

/// What to do now: wait, record a skip with its reason code (not a try: the same day may still send),
/// or send.
public enum NoteDecision: Equatable, Sendable {
    case wait(NoteWait)
    case skip(String)
    case send
}

/// Everything `NoteWordingPolicy.decide` looks at, read by the app on the main actor.
public struct NoteWordingInputs: Sendable {
    /// The switch on this phone.
    public var switchOn: Bool
    /// Sample mode (the app shows made-up data).
    public var sampleMode: Bool
    /// The app is active on screen.
    public var onScreen: Bool
    /// A ring sync is running.
    public var syncRunning: Bool
    /// A note request or a switch-on test is in flight.
    public var inFlight: Bool
    /// Today's ledger record has a sent payload (`PhoneNoteLedger.sentToday`).
    public var sentToday: Bool
    /// The ledger's last send, on any day (`PhoneNoteLedger.lastSentAt`).
    public var lastSentAt: Date?
    /// Today's facts: `last_night` and `body_signals`.
    public var lastNight: String
    public var bodySignals: Bool
    /// The model id in this build, unchecked (`ClaudeNote.validModel` checks it).
    public var modelID: String?
    /// The Keychain holds a key (asked without reading it).
    public var hasKey: Bool
    public var log: PhoneSyncLog
    public var night: NightOnPhone
    public var now: Date

    public init(switchOn: Bool, sampleMode: Bool, onScreen: Bool, syncRunning: Bool, inFlight: Bool,
                sentToday: Bool, lastSentAt: Date?, lastNight: String, bodySignals: Bool, modelID: String?,
                hasKey: Bool, log: PhoneSyncLog, night: NightOnPhone, now: Date) {
        self.switchOn = switchOn
        self.sampleMode = sampleMode
        self.onScreen = onScreen
        self.syncRunning = syncRunning
        self.inFlight = inFlight
        self.sentToday = sentToday
        self.lastSentAt = lastSentAt
        self.lastNight = lastNight
        self.bodySignals = bodySignals
        self.modelID = modelID
        self.hasKey = hasKey
        self.log = log
        self.night = night
        self.now = now
    }
}

public enum NoteWordingPolicy {
    /// The table of spec 3.5, checked in order; the first rule that applies wins.
    ///
    ///  1. switch off: wait(.off)
    ///  2. sample mode: wait(.sampleMode)
    ///  3. the app is not on screen: wait(.notOnScreen)
    ///  4. a sync is running: wait(.syncRunning)
    ///  5. a request or test is in flight: wait(.inFlight)
    ///  6. today's record was sent: wait(.doneToday)
    ///  7. the last send is in the future (the clock went back), under 6 hours ago, or on the current
    ///     local day: wait(.tooSoon). The same-day part matters only after a ledger file gave no ledger
    ///     (`PhoneNoteLedger.load` sets the last send to now): it errs toward losing that day's note,
    ///     never toward a second request
    ///  8. before today's wake time, or at or after 22:00: wait(.outsideHours)
    ///  9. no complete full pull today at or after the wake time: wait(.noMorningSync)
    /// 10. yesterday's steps not read on the current day: wait(.stepsNotRead)
    /// 11. no night for today on the phone: wait(.nightNotHere)
    /// 12. the night is not settled (the last read that brought nights back left it as it was, or the
    ///     most re-reads were made): wait(.nightNotSettled)
    /// 13. last night not recorded: skip("nothing_to_send")
    /// 14. body signals: skip("body_signals")
    /// 15. no valid model id in this build: skip("model_not_set")
    /// 16. no key in the Keychain: skip("key_missing")
    /// 17. otherwise: send
    ///
    /// The model and the key come last, so a build without them records no skip before the morning's
    /// night is settled.
    public static func decide(_ inputs: NoteWordingInputs, policy: AutoSyncPolicy) -> NoteDecision {
        let now = inputs.now
        let calendar = policy.calendar
        if !inputs.switchOn { return .wait(.off) }
        if inputs.sampleMode { return .wait(.sampleMode) }
        if !inputs.onScreen { return .wait(.notOnScreen) }
        if inputs.syncRunning { return .wait(.syncRunning) }
        if inputs.inFlight { return .wait(.inFlight) }
        if inputs.sentToday { return .wait(.doneToday) }
        if let last = inputs.lastSentAt,
           last > now || now.timeIntervalSince(last) < ClaudeNote.minHoursBetween * 3600
               || calendar.isDate(last, inSameDayAs: now) {
            return .wait(.tooSoon)
        }
        let wake = policy.wake(on: now)
        if now < wake || now >= policy.time(policy.nightRereadEndMinute, on: now) { return .wait(.outsideHours) }
        guard let full = inputs.log.lastFullSync, calendar.isDate(full, inSameDayAs: now), full >= wake else {
            return .wait(.noMorningSync)
        }
        guard let steps = inputs.log.yesterdaysStepsReadAt, calendar.isDate(steps, inSameDayAs: now) else {
            return .wait(.stepsNotRead)
        }
        guard let end = inputs.night.end else { return .wait(.nightNotHere) }
        guard inputs.log.nightEndBeforeReread == end || inputs.log.nightRereads >= policy.maxNightRereads else {
            return .wait(.nightNotSettled)
        }
        if inputs.lastNight != "recorded" { return .skip("nothing_to_send") }
        if inputs.bodySignals { return .skip("body_signals") }
        if ClaudeNote.validModel(inputs.modelID) == nil { return .skip("model_not_set") }
        if !inputs.hasKey { return .skip("key_missing") }
        return .send
    }

    /// Whether the switch-on test may run now: none in flight, and fewer than `ClaudeNote.maxTestsPerDay`
    /// tests on the current day (by each test's local time, `SelfTestRecord.at`).
    public static func mayTest(tests: [SelfTestRecord], inFlight: Bool, now: Date, calendar: Calendar) -> Bool {
        if inFlight { return false }
        let today = String(WallClock.isoMinute(now, timeZone: calendar.timeZone).prefix(10))
        return tests.filter { $0.at.prefix(10) == today }.count < ClaudeNote.maxTestsPerDay
    }
}
