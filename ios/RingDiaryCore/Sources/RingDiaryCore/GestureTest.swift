import Foundation

// The gesture test page's rules and words (test builds only; the gesture design, stage A, reads only),
// kept apart from Bluetooth so they are tested on Linux: who may use the ring's connection while the test
// or a sync runs, the page's state, and its wording. The page itself is compiled only with the build flag
// RING_GESTURE_TEST.

/// Who is using the ring's connection, as far as the lock needs to know. A sync takes the connection over
/// and lets the ring go at its end, so a sync and the gesture test must never overlap.
public struct RingLinkLock: Equatable, Sendable {
    /// A sync of any kind is running (Sync now, an automatic sync, a sync or a steps read on opening the
    /// app).
    public var syncRunning: Bool
    /// Choose my ring is searching.
    public var findingRing: Bool
    /// The gesture test is running.
    public var gestureTestRunning: Bool
    /// A page holds the ring's connection for itself (a Ring nearby session, or the blink test), from its
    /// start until its run has let the ring go.
    public var exclusiveLinkUse: Bool

    public init(syncRunning: Bool = false, findingRing: Bool = false, gestureTestRunning: Bool = false,
                exclusiveLinkUse: Bool = false) {
        self.syncRunning = syncRunning
        self.findingRing = findingRing
        self.gestureTestRunning = gestureTestRunning
        self.exclusiveLinkUse = exclusiveLinkUse
    }

    /// Whether a sync may start now: Sync now, an automatic sync (also one a completed pending connect
    /// would start), a whole sync on opening the app, or the steps read on opening the app. Never while
    /// the gesture test runs. (The app's own rules, such as one sync at a time, still apply.)
    public var maySync: Bool { !gestureTestRunning }

    /// Whether the pending connect may be armed, or a pending connect that completed may be acted on.
    /// Never while the gesture test runs: the test owns the connection and lets the ring go itself.
    public var mayUsePendingConnect: Bool { !gestureTestRunning }

    /// Whether Choose my ring may start. Never while the gesture test runs.
    public var mayFindRing: Bool { !gestureTestRunning }

    /// Whether the gesture test may start: only while no sync runs, Choose my ring is not searching and no
    /// other test runs, and no page holds the connection (`exclusiveLinkUse`).
    public var mayStartGestureTest: Bool { !syncRunning && !findingRing && !gestureTestRunning && !exclusiveLinkUse }
}

/// Why a gesture test could not finish, in the page's terms. The app maps the run's ending to one of these.
public enum GestureTestStop: Equatable, Sendable {
    /// The ring was not reached (not found, Bluetooth off, the connection failed).
    case notReached
    /// The phone's guard did not allow the read (for example a probe marker); nothing was sent for it.
    case notAllowed
    /// The ring answered with its error reply.
    case errorReply
    /// No reply came within 3 seconds.
    case noReply
    /// The connection dropped.
    case linkDropped
    /// Writing to the ring failed.
    case writeFailed
    /// The test was stopped (the Stop button, leaving the page, or the app no longer being active, for
    /// example in the background or under Control Center).
    case cancelled
    /// The battery reply was not a level above 10 % off the charger, so the gesture setting read was
    /// not sent.
    case batteryOutOfRange
    /// The battery reply could not be read as a battery level, so the gesture setting read was not sent.
    case batteryUnreadable
}

/// Which of the two reads a line is about.
public enum GestureTestRead: Equatable, Sendable {
    case battery
    case gestureSetting
}

/// How a gesture test ended, in the page's terms.
public enum GestureTestOutcome: Equatable, Sendable {
    /// Both replies came.
    case finished
    /// It stopped early, during this read (nil when the stop is not tied to one read: the ring was not
    /// reached, or it was a cancel).
    case stopped(GestureTestStop, GestureTestRead?)
}

/// What the gesture test page shows at the top.
public enum GestureTestState: Equatable, Sendable {
    /// No ring is chosen yet.
    case noRing
    /// Ready to ask the ring.
    case ready
    /// A sync (or Choose my ring) is using the ring; the test cannot start until it has finished.
    case waitingForSync
    /// The test is running.
    case asking
    /// The last test got both replies.
    case done
    /// The last test stopped early.
    case couldNotFinish(GestureTestStop, GestureTestRead?)

    /// The state for what is going on now and how the last test ended (`last` is nil before the first
    /// test).
    public static func current(hasRing: Bool, lock: RingLinkLock, last: GestureTestOutcome?) -> GestureTestState {
        if lock.gestureTestRunning { return .asking }
        guard hasRing else { return .noRing }
        if !lock.mayStartGestureTest { return .waitingForSync }
        switch last {
        case nil: return .ready
        case .finished?: return .done
        case .stopped(let stop, let read)?: return .couldNotFinish(stop, read)
        }
    }

    /// Whether the page's button may start a test.
    public var canStart: Bool {
        switch self {
        case .ready, .done, .couldNotFinish: return true
        case .noRing, .waitingForSync, .asking: return false
        }
    }
}

/// The gesture test page's words. Plain, and true of what the test does: at most two reads, nothing changed.
public enum GestureTestWording {
    public static let title = "Gesture test"
    public static let entry = "Gesture test"
    public static let entryFooter = "Only in this test build."
    public static let about =
        "This test asks the ring how its gestures are set. Nothing on the ring changes. It reads the battery first, then the gesture setting, and then lets the ring go. It asks about gestures only when the battery is above 10 % and the ring is off the charger."
    public static let button = "Ask the ring"
    public static let stop = "Stop"
    public static let deleteLog = "Delete the test log"
    public static let logFooter =
        "The test log keeps each packet the test sent, and each it read from the ring before it stopped, as hex, with its time. It is kept in the app on this phone, and the app sends it nowhere."
    public static let repliesHeader = "Packets"
    public static let readingHeader = "What the reply may mean"

    /// The line at the top of the page.
    public static func status(_ state: GestureTestState) -> String {
        switch state {
        case .noRing: return "Choose your ring first: tap Choose my ring on the Ring tab."
        case .ready: return "Ready. The test takes a few seconds."
        case .waitingForSync: return "The ring is busy with a sync or a search for rings. The test can start when it is done."
        case .asking: return "Asking the ring…"
        case .done: return "Done. Both replies came. Nothing on the ring was changed."
        case .couldNotFinish(let stop, let read): return couldNotFinish(stop, read: read)
        }
    }

    /// "Could not finish: no reply to the gesture setting read within 3 seconds. Nothing on the ring was changed."
    public static func couldNotFinish(_ stop: GestureTestStop, read: GestureTestRead?) -> String {
        let which = read.map { $0 == .battery ? "the battery read" : "the gesture setting read" } ?? "the test"
        let why: String
        switch stop {
        case .notReached: why = "the ring was not reached"
        case .notAllowed: why = "the phone's guard did not allow " + which
        case .errorReply: why = "the ring answered " + which + " with an error"
        case .noReply: why = "no reply to " + which + " within 3 seconds"
        case .linkDropped: why = "the connection dropped during " + which
        case .writeFailed: why = "sending " + which + " failed"
        case .cancelled: why = "the test was stopped"
        case .batteryOutOfRange:
            why = "the test asks about gestures only when the battery is above 10 % and the ring is off the charger"
        case .batteryUnreadable: why = "the battery reply could not be read, so the test did not ask about gestures"
        }
        return "Could not finish: " + why + ". Nothing on the ring was changed."
    }

    /// "sent 21:40:05" or "received 21:40:05": a packet's direction and its time, 24-hour.
    public static func packetLabel(sent: Bool, time: String) -> String {
        (sent ? "sent " : "received ") + time
    }

    /// "Battery 76%, not on the charger", from the battery reply as the app read it.
    public static func battery(percent: Int, charging: Bool) -> String {
        "Battery \(percent)%, " + (charging ? "on the charger" : "not on the charger")
    }

    /// "3B 01 01 00 ...": the bytes as upper-case hex pairs, separated by spaces.
    public static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// A reading of the gesture reply, always labelled as a guess: the reply's layout has not been seen
    /// on this ring. Nil for an error reply or a packet that is not 16 bytes.
    public static func guess(_ reply: [UInt8]) -> String? {
        guard reply.count == 16 else { return nil }
        if reply[0] & 0x80 != 0 { return nil }
        guard reply[0] == 0x3B, reply[1] == 0x01, reply[2] == 0x01 else {
            return "The reply does not start with 3B 01 01, so it cannot be read, even as a guess."
        }
        let mode = reply[3]
        let strength = reply[4]
        var text = "If the reply is laid out as expected: mode \(hex([mode])), strength \(strength)."
        if mode == 0 {
            text += " Mode 00 would mean gestures are off."
        } else {
            text += " A mode other than 00 would mean gestures are on."
        }
        if reply[5..<15].contains(where: { $0 != 0 }) {
            text += " Bytes 5 to 14 are not all 00, so the reply may hold more than a mode and a strength."
        }
        return text + " This layout is a guess: it has not been checked on this ring."
    }
}
