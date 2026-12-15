import Foundation
import RingDiaryCore

/// App-level runtime metadata (provisioning expiry, Simulator sample-mode switches) and the shared
/// background queue / iCloud download waiter used by phone backup and restore file I/O.
@MainActor
final class SummaryModel: ObservableObject {
    /// Dedicated queue for blocking `NSFileCoordinator` and iCloud download polling so Swift Concurrency's
    /// cooperative thread pool is never stalled.
    nonisolated static let icloudIOQueue = DispatchQueue(label: "roshiring.icloud-io", qos: .userInitiated,
                                                         attributes: .concurrent)

    nonisolated static func runBlockingIO<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            icloudIOQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    /// When this install stops opening (free Apple ID: 7 days after install), or nil.
    private(set) var appExpiryDate: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return AppExpiry.expirationDate(profile: data)
    }()

    /// Sample mode, for screenshots in the Simulator only (see the screenshots job in ci.yml).
    /// Debug Simulator builds read the sample database named by RING_DIARY_DEMO_DB (or RING_DIARY_DEMO_FILE)
    /// and never save anything. Phone builds don't contain this code.
    private(set) var isDemo = false
    private(set) var demoScreen: String?

    init() {
#if DEBUG && targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if env["RING_DIARY_DEMO_FILE"] != nil || env["RING_DIARY_DEMO_DB"] != nil {
            isDemo = true
            demoScreen = env["RING_DIARY_DEMO_SCREEN"]
            appExpiryDate = Date().addingTimeInterval(6 * 86_400 + 3_600)
            let hour = demoScreen == "activity-today" ? 10 : 8
            DashboardDates.fixedNow = Calendar.current.date(bySettingHour: hour, minute: 15, second: 0, of: Date())
        }
#endif
    }

    nonisolated enum DownloadState { case ready, stillDownloading, missing }

    /// Polls until an iCloud Drive item finishes downloading, or until the timeout elapses.
    nonisolated static func waitForDownload(_ file: URL, seconds: TimeInterval,
                                            shouldCancel: (() -> Bool)? = nil) -> DownloadState {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if shouldCancel?() == true { return .stillDownloading }
            if let values = try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
               let status = values.ubiquitousItemDownloadingStatus {
                if status == .current || status == .downloaded { return .ready }
            } else if FileManager.default.fileExists(atPath: file.path) {
                return .ready
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let placeholder = file.deletingLastPathComponent()
            .appendingPathComponent(".\(file.lastPathComponent).icloud").path
        let exists = FileManager.default.fileExists(atPath: file.path)
            || FileManager.default.fileExists(atPath: placeholder)
        return exists ? .stillDownloading : .missing
    }
}
