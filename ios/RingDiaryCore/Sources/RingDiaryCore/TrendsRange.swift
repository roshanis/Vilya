import Foundation

/// Display state of the Trends range charts (7d, 30d, 90d, 1y).
public enum TrendsRangeState: Equatable, Sendable {
    /// Data for the selected range is ready to draw.
    case ready
    /// An extended window (90 or 365 days) is loading from the local store.
    case loading
    /// A ring sync is running, so the extended store read waits and retries automatically when it ends.
    case waitingForSync
    /// The extended store read failed for a non-sync reason.
    case failed
}

/// Equatable task identity for `TrendsScreen`'s on-demand 90-day / 1-year loader.
public struct TrendsLoadKey: Equatable, Sendable {
    public let range: Int
    public let version: Int
    public let today: String?
    public let reloadToken: Int
    public let active: Bool
    public let isSyncing: Bool

    public init(range: Int, version: Int, today: String?, reloadToken: Int, active: Bool, isSyncing: Bool) {
        self.range = range
        self.version = version
        self.today = today
        self.reloadToken = reloadToken
        self.active = active
        self.isSyncing = isSyncing
    }

    /// Extended reads run only while the app is active, for windows beyond 30 days, and while no sync holds the store.
    public var shouldLoad: Bool {
        active && range > TrendsRange.defaultDays && !isSyncing
    }
}

/// Opaque token identifying one in-flight extended Trends read so stale completions never overwrite newer reloads.
public struct TrendsLoadTicket: Equatable, Sendable {
    public let token: Int
    public let ticketID: Int

    public init(token: Int, ticketID: Int) {
        self.token = token
        self.ticketID = ticketID
    }
}

/// Rules, wording, and reload state for Trends range selection (7d / 30d / 90d / 1y).
public enum TrendsRange {
    public static let defaultDays = 30
    public static let maxDays = 365
    public static let options: [Int] = [7, 30, 90, 365]

    public static let waitingForSyncNotice = "Your ring is syncing… these days appear when it ends."
    public static let failedNotice = "Couldn't read your ring data just now. Pull down or tap Try again."

    public static func clamp(_ count: Int) -> Int {
        max(defaultDays, min(maxDays, count))
    }

    public static func pickerLabel(for range: Int) -> String {
        switch range {
        case 7: return "7d"
        case 30: return "30d"
        case 90: return "90d"
        default: return "1y"
        }
    }

    public static func loadingNotice(for range: Int) -> String {
        range == 90 ? "Loading the last 90 days…" : "Loading the last year…"
    }

    public static func state(range: Int, hasExtendedData: Bool, loadingRange: Int?, busyRange: Int?,
                             failedRange: Int?, isSyncing: Bool) -> TrendsRangeState {
        if range <= defaultDays || hasExtendedData {
            return .ready
        }
        if isSyncing || busyRange == range {
            return .waitingForSync
        }
        if failedRange == range && loadingRange != range {
            return .failed
        }
        return .loading
    }

    /// Honest subtitle for the Trends header: never labels a missing or loading extended window as 90 days or a year.
    public static func subtitle(range: Int, state: TrendsRangeState, fromMacSource: Bool = false) -> String {
        let span: String
        switch state {
        case .ready:
            switch range {
            case 7: span = "The last 7 days with data"
            case 30: span = "The last 30 days with data"
            case 90: span = "The last 90 days with data"
            default: span = "The last year with data"
            }
        case .loading:
            span = loadingNotice(for: range)
        case .waitingForSync:
            span = "Your ring is syncing…"
        case .failed:
            span = range == 90 ? "Couldn't read the last 90 days" : "Couldn't read the last year"
        }
        return fromMacSource ? "From this phone · " + span : span
    }

    /// Disambiguates duplicate short day labels ("15 Dec") with the 4-digit year when a 365-day window spans two years.
    public static func displayLabel(iso: String, shortLabel: String, duplicateShortLabels: Set<String>) -> String {
        guard duplicateShortLabels.contains(shortLabel), iso.count >= 4 else { return shortLabel }
        return shortLabel + " " + String(iso.prefix(4))
    }

    /// Short labels that appear more than once in `items` (for example across a 1-year window with skipped days).
    public static func duplicateShortLabels(_ shortLabels: [String]) -> Set<String> {
        var seen: Set<String> = []
        var duplicates: Set<String> = []
        for label in shortLabels {
            if !seen.insert(label).inserted {
                duplicates.insert(label)
            }
        }
        return duplicates
    }
}

/// Pure value-type state machine tracking cached 90-day and 1-year windows across syncs, reloads, and day rollovers.
public struct TrendsRangeStore<Day: Sendable>: Sendable {
    public private(set) var entries: [Int: [Day]] = [:]
    public private(set) var loadingRange: Int?
    public private(set) var busyRange: Int?
    public private(set) var failedRange: Int?
    public private(set) var reloadToken: Int = 0
    public private(set) var activeTicketID: Int = 0
    public private(set) var dataVersion: Int?
    public private(set) var today: String?

    public init() {}

    /// Synchronously invalidates cached extended windows and advances `reloadToken` at the start of a dashboard reload.
    public mutating func beginReload() {
        reloadToken &+= 1
        activeTicketID &+= 1
        entries = [:]
        loadingRange = nil
        busyRange = nil
        failedRange = nil
    }

    /// Updates the known calendar day when `dashboardIndex` completes; invalidates extended windows on midnight rollover.
    public mutating func updateToday(_ freshToday: String) {
        if let previous = today, previous != freshToday {
            beginReload()
        }
        today = freshToday
    }

    /// Starts an extended-window load if needed, returning a ticket that must match on completion.
    public mutating func beginLoad(count: Int, version: Int, today currentToday: String?,
                                   force: Bool = false) -> TrendsLoadTicket? {
        if let previousVersion = dataVersion, previousVersion != version {
            activeTicketID &+= 1
            entries = [:]
            loadingRange = nil
            busyRange = nil
            failedRange = nil
        }
        dataVersion = version
        if let currentToday {
            if let previousToday = today, previousToday != currentToday {
                activeTicketID &+= 1
                entries = [:]
                loadingRange = nil
                busyRange = nil
                failedRange = nil
            }
            today = currentToday
        }
        guard count > TrendsRange.defaultDays else { return nil }
        if !force, entries[count] != nil { return nil }
        if !force, loadingRange == count { return nil }
        activeTicketID &+= 1
        loadingRange = count
        if busyRange == count { busyRange = nil }
        if failedRange == count { failedRange = nil }
        return TrendsLoadTicket(token: reloadToken, ticketID: activeTicketID)
    }

    /// Clears `loadingRange` if the cancelled task is still the active ticket.
    public mutating func cancelLoad(ticket: TrendsLoadTicket) {
        guard ticket.token == reloadToken, ticket.ticketID == activeTicketID else { return }
        loadingRange = nil
    }

    /// Commits loaded extended trends if `ticket` and `version` are still current.
    @discardableResult
    public mutating func finishLoad(count: Int, ticket: TrendsLoadTicket, version: Int, days: [Day]) -> Bool {
        guard ticket.token == reloadToken, ticket.ticketID == activeTicketID, dataVersion == version else {
            return false
        }
        entries[count] = days
        if loadingRange == count { loadingRange = nil }
        if busyRange == count { busyRange = nil }
        if failedRange == count { failedRange = nil }
        return true
    }

    /// Records `StoreError.busy` so the UI shows sync progress and retries once `isSyncing` clears.
    @discardableResult
    public mutating func markBusy(count: Int, ticket: TrendsLoadTicket, version: Int) -> Bool {
        guard ticket.token == reloadToken, ticket.ticketID == activeTicketID, dataVersion == version else {
            return false
        }
        if loadingRange == count { loadingRange = nil }
        busyRange = count
        if failedRange == count { failedRange = nil }
        return true
    }

    /// Records a non-sync read failure so the UI offers retry instead of silently showing 30 days.
    @discardableResult
    public mutating func markFailed(count: Int, ticket: TrendsLoadTicket, version: Int) -> Bool {
        guard ticket.token == reloadToken, ticket.ticketID == activeTicketID, dataVersion == version else {
            return false
        }
        if loadingRange == count { loadingRange = nil }
        if busyRange == count { busyRange = nil }
        failedRange = count
        return true
    }

    public func state(for range: Int, isSyncing: Bool) -> TrendsRangeState {
        TrendsRange.state(
            range: range,
            hasExtendedData: entries[range] != nil,
            loadingRange: loadingRange,
            busyRange: busyRange,
            failedRange: failedRange,
            isSyncing: isSyncing
        )
    }

    /// Returns the days to plot for `range`, or `nil` while an extended range (90d / 1y) has not finished loading.
    public func shownDays(for range: Int, defaultTrends: [Day]) -> [Day]? {
        if range <= TrendsRange.defaultDays {
            return Array(defaultTrends.suffix(range))
        }
        guard let extended = entries[range] else { return nil }
        return Array(extended.suffix(range))
    }
}
