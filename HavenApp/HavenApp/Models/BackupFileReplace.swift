import Foundation

/// Puts a finished backup where the person chose. The backup already there is
/// touched only once the new one is complete beside it, on the same drive, so
/// a full or unplugged drive never leaves them with neither.
enum BackupFileReplace {
    static func move(_ new: URL, to destination: URL, files: FileManager = .default) throws {
        guard files.fileExists(atPath: destination.path) else {
            do {
                try files.moveItem(at: new, to: destination)
            } catch {
                // A copy to another drive that stopped halfway is not a backup.
                if files.fileExists(atPath: new.path) { try? files.removeItem(at: destination) }
                throw error
            }
            return
        }
        // The folder macOS gives for this is on the destination's drive, and
        // a sandboxed app may write there but not next to the file.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let ready = folder.appendingPathComponent(destination.lastPathComponent)
        try files.copyItem(at: new, to: ready)
        _ = try files.replaceItemAt(destination, withItemAt: ready)
        try? files.removeItem(at: new)
    }
}
