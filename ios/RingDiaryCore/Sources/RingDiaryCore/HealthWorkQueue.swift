import Foundation

/// Which Apple Health work may start, one at a time: an export run, or "Remove what Roshi Ring sent to
/// Health". The app keeps one of these on the main thread and asks it before it starts anything, so a run
/// and a removal never overlap, and no second run starts while one is in progress.
///
/// - A trigger that comes while nothing is in progress starts a run when `mayRun` allows it, and is
///   dropped otherwise.
/// - A trigger that comes while a run or a removal is in progress is kept (once per kind of trigger).
/// - A removal asked for while a run is in progress waits for that run to end; it then starts before
///   anything else.
/// - When the work in progress ends (and, for a run, its report is stored), `workEnded` starts the waiting
///   removal, if any; otherwise it asks `mayRun` again for the kept triggers and starts at most one more
///   run if any of them is allowed. The kept triggers are then forgotten.
public struct HealthWorkQueue: Equatable, Sendable {
    public enum Work: Equatable, Sendable {
        case run, remove
    }

    /// The work in progress, or nil.
    public private(set) var current: Work?
    /// The triggers that came while work was in progress, in the order they first came.
    public private(set) var kept: [HealthTrigger] = []
    /// A removal waits for the run in progress.
    public private(set) var removalWaiting = false

    public init() {}

    /// A trigger came. True: start a run now (the queue now counts it as in progress). False: nothing starts,
    /// because work is in progress (the trigger is kept) or `mayRun` does not allow it (it is dropped).
    public mutating func trigger(_ trigger: HealthTrigger, mayRun: (HealthTrigger) -> Bool) -> Bool {
        if current != nil {
            if !kept.contains(trigger) { kept.append(trigger) }
            return false
        }
        guard mayRun(trigger) else { return false }
        current = .run
        return true
    }

    /// The person confirmed Remove. True: start the removal now. False: a run is in progress, and the removal
    /// starts when it ends (`workEnded`), or a removal is already in progress.
    public mutating func removeRequested() -> Bool {
        switch current {
        case nil:
            current = .remove
            return true
        case .run:
            removalWaiting = true
            return false
        case .remove:
            return false
        }
    }

    /// The work in progress ended. Returns the work to start now (the queue counts it as in progress), or
    /// nil when nothing starts. Called with nothing in progress, it starts nothing.
    public mutating func workEnded(mayRun: (HealthTrigger) -> Bool) -> Work? {
        guard current != nil else { return nil }
        current = nil
        if removalWaiting {
            removalWaiting = false
            current = .remove
            return .remove
        }
        let triggers = kept
        kept = []
        guard triggers.contains(where: mayRun) else { return nil }
        current = .run
        return .run
    }
}
