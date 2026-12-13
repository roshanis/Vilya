import Foundation

/// Temporary files made for the share sheet (the doctor report and the plain data). Each set is written in its
/// own folder, named by its request's id, so that cleaning up one set never touches another.
public enum TempExport {
    /// Writes the files in order into `dir`, made new, and returns their URLs. If any write fails, the whole
    /// folder is removed and the error is thrown, so no partial set stays on disk.
    public static func write(into dir: URL, files: [(name: String, bytes: () throws -> Data)],
                             folderAttributes: [FileAttributeKey: Any] = [:],
                             options: Data.WritingOptions = [.atomic]) throws -> [URL] {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: folderAttributes)
            var urls: [URL] = []
            for file in files {
                let url = dir.appendingPathComponent(file.name)
                try file.bytes().write(to: url, options: options)
                urls.append(url)
            }
            return urls
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// Which request may still show its files. A new request, or the page closing, makes every older one stale:
    /// a stale request removes its own folder when its writing ends and shows nothing.
    public struct Ticket: Sendable, Equatable {
        public private(set) var current: UUID?

        public init() {}

        public mutating func start() -> UUID {
            let id = UUID()
            current = id
            return id
        }

        public mutating func invalidate() { current = nil }

        public func isCurrent(_ id: UUID) -> Bool { current == id }
    }
}
