// RingSync: the gesture test, stage A (reads only).
// Source of truth: the gesture design, section 5, "Stage A, reads only", and the RingKit API.
//
// Over any `RingLink`: connect, discover, the battery read (`03`), then the gesture setting read
// (`3B 01 01`), then let the ring go. Nothing else is ever sent, and nothing on the ring is changed: both
// requests are reads. The gesture setting read is sent only when the battery reply reads as a battery
// level in `batteryRange` (above 10 %) and not charging (the rule before the script); when a
// battery reply came but is not such a level, the run ends with `.batteryNotReady` (unless it was
// cancelled). Each reply is waited for at most `replyTimeout` (3 s by default), also when other packets
// come in meanwhile. The run also stops when the ring is not reached, the guard refuses a request, a
// write fails, an error reply comes, no reply comes, the link drops or the run is cancelled. It returns
// every packet it sent and every UART packet it took from the link while waiting for a reply, until the
// last reply or the stop, each with the time the run handled it, and how it ended. Packets the ring sends
// after that are not read. It stores nothing in the ring database.
//
// This is the only code that gives the guard `GestureAccess.read`; the sync engine never does.
import Foundation
import RingGuard
import RingProtocol
import RingTime

/// The two reads of the gesture test, in the order they are sent.
public enum GestureTestStep: String, Sendable, Equatable, CaseIterable {
    /// `03`: the battery (docs/PROTOCOL.md §5).
    case battery
    /// `3B 01 01`: how the ring's gestures are set.
    case gestureSetting

    /// The request this step sends.
    public var command: RingCommand {
        switch self {
        case .battery: return .battery
        case .gestureSetting: return .gestureRead
        }
    }
}

/// How a gesture test ended.
public enum GestureTestEnd: Sendable, Equatable {
    /// Both replies came.
    case finished
    /// The ring was not reached: connecting, or finding its services, failed. Nothing was written.
    case notReached(RingLinkError)
    /// The battery reply came, but it was not a level in `GestureTestRun.batteryRange` off the charger,
    /// so the gesture setting read was not sent. The reading, or nil when the reply could not be read as
    /// a battery level.
    case batteryNotReady(BatteryStatus?)
    /// The guard refused the step's request (for example below read-only mode); it was not written.
    case refused(GestureTestStep, GuardRefusal)
    /// Writing the step's request failed.
    case writeFailed(GestureTestStep)
    /// The ring answered the step with the error form of its id (`83` for the battery, `BB` for the
    /// gesture setting; docs/PROTOCOL.md §2). `id` is byte 0 as received.
    case errorReply(GestureTestStep, id: UInt8)
    /// No reply to the step within `replyTimeout`.
    case noReply(GestureTestStep)
    /// The link dropped while the step was written or waited for.
    case linkDropped(GestureTestStep)
    /// The run was cancelled (`cancel()`, or the task running it was cancelled).
    case cancelled
    /// This run object was already running a test; nothing was done.
    case alreadyRunning
}

/// One UART packet of a gesture test, as bytes, with when the run sent it or took it from the link.
public struct GestureTestPacket: Sendable, Equatable {
    public enum Direction: String, Sendable, Equatable {
        case sent
        case received
    }

    public let direction: Direction
    public let bytes: [UInt8]
    /// Time since the run started, on the run's clock.
    public let elapsed: Duration
    /// The phone's wall clock then.
    public let time: WallSecond

    public init(direction: Direction, bytes: [UInt8], elapsed: Duration, time: WallSecond) {
        self.direction = direction
        self.bytes = bytes
        self.elapsed = elapsed
        self.time = time
    }

    /// "3B 01 01 00 ..." style text.
    public var hex: String { RingHex.string(bytes) }

    /// The test log's line: the wall-clock time (24-hour), whether it was sent or received, the hex.
    /// For example "2026-11-19 21:40:05 sent 03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 03".
    public var logLine: String {
        time.iso.replacingOccurrences(of: "T", with: " ") + " " + direction.rawValue + " " + hex
    }
}

/// What one gesture test did.
public struct GestureTestResult: Sendable, Equatable {
    public let end: GestureTestEnd
    /// Every packet the run sent, and every UART packet it took from the link while waiting for a reply,
    /// until the last reply or the stop, in the order the run handled them, each with the time it did.
    /// Packets that answer neither read (the ring's own notices) are here too. Packets the ring sends
    /// after the last reply or the stop are not read, so they are not here.
    public let packets: [GestureTestPacket]
    /// The packet that ended the battery read (its reply, or its error reply), if one came.
    public let batteryReply: [UInt8]?
    /// The packet that ended the gesture setting read (its reply, or its error reply), if one came.
    public let gestureReply: [UInt8]?
    /// How long the run took, on its clock.
    public let duration: Duration

    public init(end: GestureTestEnd, packets: [GestureTestPacket], batteryReply: [UInt8]?, gestureReply: [UInt8]?,
                duration: Duration) {
        self.end = end
        self.packets = packets
        self.batteryReply = batteryReply
        self.gestureReply = gestureReply
        self.duration = duration
    }

    /// The battery reply read as docs/PROTOCOL.md §5 describes it, when it is one.
    public var battery: BatteryStatus? { GestureTestRun.batteryStatus(batteryReply) }

    /// The test log's lines, one per packet: time, direction and hex only.
    public var logLines: [String] { packets.map(\.logLine) }
}

/// Runs the gesture test, stage A, once per `run()`.
public actor GestureTestRun {
    /// The longest wait for each reply.
    public static let defaultReplyTimeout: Duration = .seconds(3)
    /// The battery levels, in percent, at which the run goes on to the gesture setting read: above 10 %
    /// (changed on 2026-11-19 from the design's "battery 40-90 %"; both requests are reads, so a full ring
    /// needs no limit). Off the charger is needed too.
    public static let batteryRange: ClosedRange<Int> = 11...100

    public nonisolated let link: any RingLink
    /// The mode this build was approved for. The effective mode is min(build mode, marker); the gesture
    /// setting read needs read-only or higher.
    public nonisolated let buildMode: GuardMode
    public nonisolated let replyTimeout: Duration
    public nonisolated let connectTimeout: Duration
    public nonisolated let discoveryTimeout: Duration

    private let markerMode: @Sendable () -> GuardMode
    private let wallNow: @Sendable () -> WallSecond
    private let clock: any SyncClock
    private let cancelFlag = CancelFlag()
    private var running = false

    /// - Parameters:
    ///   - markerMode: the mode the owner's marker allows, read before each request.
    ///   - wallNow: the phone's local wall clock, for the guard and for each packet's time.
    ///   - clock: the monotonic clock for the waits; `FakeRing` passes its virtual clock.
    public init(link: any RingLink, buildMode: GuardMode, markerMode: @escaping @Sendable () -> GuardMode,
                wallNow: @escaping @Sendable () -> WallSecond, clock: any SyncClock = SystemSyncClock(),
                replyTimeout: Duration = GestureTestRun.defaultReplyTimeout,
                connectTimeout: Duration = SyncTimeouts.standard.connect,
                discoveryTimeout: Duration = SyncTimeouts.standard.discovery) {
        self.link = link
        self.buildMode = buildMode
        self.markerMode = markerMode
        self.wallNow = wallNow
        self.clock = clock
        self.replyTimeout = replyTimeout
        self.connectTimeout = connectTimeout
        self.discoveryTimeout = discoveryTimeout
    }

    /// Asks the running test to stop. The run stops at its next wait or check and lets the ring go. It
    /// reports `.cancelled`, unless the wait the cancel landed in had already brought the last reply (then
    /// `.finished`), an error reply or a link drop (then that ending).
    /// A cancel before `run` starts cancels that run.
    public nonisolated func cancel() {
        cancelFlag.set()
    }

    /// Connect, discover, the battery read, the gesture setting read (only when the battery reply is a
    /// level in `batteryRange` off the charger), disconnect. Never throws. The link is always let go at
    /// the end, also after a failure or a cancel.
    public func run() async -> GestureTestResult {
        let started = clock.elapsed
        guard !running else {
            return GestureTestResult(end: .alreadyRunning, packets: [], batteryReply: nil, gestureReply: nil,
                                     duration: .zero)
        }
        running = true
        defer {
            running = false
            cancelFlag.clear()
        }
        let recorder = GestureTestRecorder(started: started)
        let end = await steps(recorder)
        // The link lets the ring go even when the task running this test was cancelled.
        await link.disconnect()
        return GestureTestResult(end: end, packets: recorder.packets, batteryReply: recorder.replies[.battery],
                                 gestureReply: recorder.replies[.gestureSetting],
                                 duration: clock.elapsed - started)
    }

    // MARK: - Steps

    private func steps(_ recorder: GestureTestRecorder) async -> GestureTestEnd {
        if isCancelled { return .cancelled }
        do {
            try await link.connect(timeout: connectTimeout)
            if isCancelled { return .cancelled }
            try await link.discover(timeout: discoveryTimeout)
        } catch let error as RingLinkError {
            return isCancelled ? .cancelled : .notReached(error)
        } catch {
            return isCancelled || error is CancellationError ? .cancelled : .notReached(.connectFailed("\(error)"))
        }
        if let end = await read(.battery, recorder) { return end }
        if isCancelled { return .cancelled }
        let reading = Self.batteryStatus(recorder.replies[.battery])
        guard let battery = reading, Self.batteryRange.contains(battery.percent), !battery.charging else {
            return .batteryNotReady(reading)
        }
        if let end = await read(.gestureSetting, recorder) { return end }
        return .finished
    }

    /// A battery reply read as docs/PROTOCOL.md §5 describes it; nil when it is not one.
    static func batteryStatus(_ bytes: [UInt8]?) -> BatteryStatus? {
        guard let bytes, let packet = try? RingPacket(validating: bytes) else { return nil }
        return BatteryStatus(reply: packet)
    }

    /// Sends one read through the guard and waits for its reply. Nil when the reply came; otherwise how
    /// the run ends.
    private func read(_ step: GestureTestStep, _ recorder: GestureTestRecorder) async -> GestureTestEnd? {
        if isCancelled { return .cancelled }
        let context = GuardContext(buildMode: buildMode, markerMode: markerMode(), hostNow: wallNow(),
                                   historyPulled: false, gesture: .read)
        let request: GuardedWrite
        do {
            request = try PacketGuard.prepare(step.command, context: context)
        } catch let refusal as GuardRefusal {
            return .refused(step, refusal)
        } catch {
            return .refused(step, GuardRefusal(.payloadShape, "the request cannot be encoded"))
        }
        do {
            try await link.write(request)
        } catch RingLinkError.notConnected {
            return isCancelled ? .cancelled : .linkDropped(step)
        } catch {
            return isCancelled || error is CancellationError ? .cancelled : .writeFailed(step)
        }
        recorder.add(.sent, request.bytes, at: clock.elapsed, time: wallNow())

        var tracker = ReplyTracker(command: step.command)
        let deadline = clock.elapsed + replyTimeout
        while true {
            if isCancelled { return .cancelled }
            let now = clock.elapsed
            if now >= deadline { return .noReply(step) }
            let event: RingLinkEvent?
            do {
                event = try await link.nextEvent(timeout: deadline - now)
            } catch {
                return isCancelled || error is CancellationError ? .cancelled : .linkDropped(step)
            }
            guard let event else { continue }
            switch event {
            case .disconnected:
                return .linkDropped(step)
            case .bigData:
                // Neither read asks for a V2 frame; a chunk is not a UART packet and is not recorded.
                continue
            case .uart(let bytes):
                recorder.add(.received, bytes, at: clock.elapsed, time: wallNow())
                guard let packet = try? RingPacket(validating: bytes) else { continue }
                switch tracker.accept(packet) {
                case .complete:
                    recorder.replies[step] = bytes
                    return nil
                case .failed(.errorReply(let id)):
                    recorder.replies[step] = bytes
                    return .errorReply(step, id: id)
                default:
                    // Not this read's reply (another id, or a notice): keep waiting until the deadline.
                    continue
                }
            }
        }
    }

    private var isCancelled: Bool { cancelFlag.isSet || Task.isCancelled }
}

/// What one gesture test has seen so far. Used only inside the run's actor.
final class GestureTestRecorder {
    let started: Duration
    var packets: [GestureTestPacket] = []
    var replies: [GestureTestStep: [UInt8]] = [:]

    init(started: Duration) {
        self.started = started
    }

    func add(_ direction: GestureTestPacket.Direction, _ bytes: [UInt8], at now: Duration, time: WallSecond) {
        packets.append(GestureTestPacket(direction: direction, bytes: bytes, elapsed: now - started, time: time))
    }
}
