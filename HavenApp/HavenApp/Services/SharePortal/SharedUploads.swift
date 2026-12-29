import Foundation

/// Files the share sheet left for the Media tab, from the moment they leave
/// the App Group inbox until each one is in the vault. They wait in a folder
/// that lasts, so an upload cut off by iOS closing the app, or one that
/// failed, is tried again the next time the app runs.
@MainActor
final class SharedUploads {
    static let shared = SharedUploads(folder: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SharedUploads", isDirectory: true))

    /// A file that still hasn't gone up after this long is let go.
    static let keepFor: TimeInterval = 7 * 24 * 3600

    private let folder: URL
    /// Handed out since the app started: each is tried once a run.
    private var tried: Set<String> = []

    init(folder: URL) { self.folder = folder }

    /// Everything to upload now: what `claim` moves in, and what an earlier
    /// run of the app didn't finish.
    func next(now: Date = Date(), claim: (URL) -> [URL]) -> [URL] {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)

        // A move keeps the file's own dates; the wait counts from here.
        for file in claim(folder) { try? fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path) }

        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }.filter { file in
            guard !tried.contains(file.lastPathComponent) else { return false }
            let since = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            guard now.timeIntervalSince(since) < Self.keepFor else {
                try? fm.removeItem(at: file)
                return false
            }
            tried.insert(file.lastPathComponent)
            return true
        }
    }

    /// `file` is in the vault. Any other file is left alone.
    func stored(_ file: URL) {
        guard file.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
