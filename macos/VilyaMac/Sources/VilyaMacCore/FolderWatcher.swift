// VilyaMacCore: lightweight DispatchSource directory watcher that triggers a debounced reload
// whenever iCloud Drive delivers a newer iPhone backup file into the watched folder.
import Foundation

public final class FolderWatcher: @unchecked Sendable {
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "vilya.mac.folder-watcher", qos: .utility)
    private var pendingWork: DispatchWorkItem?
    private let debounceSeconds: TimeInterval

    public init(debounceSeconds: TimeInterval = 0.6) {
        self.debounceSeconds = debounceSeconds
    }

    deinit {
        stop()
    }

    /// Starts watching `url` (a directory or its parent directory if `url` is a file) for write/rename events.
    public func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) {
        stop()
        var isDir: ObjCBool = false
        let target: URL
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            target = url.deletingLastPathComponent()
        } else {
            target = url
        }

        let descriptor = open(target.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        fd = descriptor

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .extend, .attrib],
            queue: queue
        )
        let debounce = debounceSeconds
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.pendingWork?.cancel()
            let item = DispatchWorkItem(block: onChange)
            self.pendingWork = item
            self.queue.asyncAfter(deadline: .now() + debounce, execute: item)
        }
        src.setCancelHandler {
            close(descriptor)
        }
        source = src
        src.resume()
    }

    public func stop() {
        pendingWork?.cancel()
        pendingWork = nil
        if let src = source {
            source = nil
            fd = -1
            src.cancel()
        } else if fd >= 0 {
            close(fd)
            fd = -1
        }
    }
}
