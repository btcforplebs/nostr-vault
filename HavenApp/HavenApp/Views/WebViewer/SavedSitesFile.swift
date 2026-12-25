import Foundation

/// The saved sites on disk: one JSON file in this app's own folder. It is
/// private (`PrivateFile`): never in a backup, on a relay, in sync or in a
/// log. A file that won't read is never written over: the list says so, and
/// a new one starts only after the old file was moved aside.
struct SavedSitesFile {
    enum Loaded: Equatable {
        case sites([SavedSite])
        /// Damaged, from a newer version, or the disk said no.
        case unreadable
    }

    private struct Contents: Codable {
        var version: Int
        var sites: [SavedSite]
    }

    private static let version = 1
    let url: URL

    static var standard: SavedSitesFile {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Haven", isDirectory: true)
        return SavedSitesFile(url: folder.appendingPathComponent("saved_sites.json"))
    }

    func load() -> Loaded {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .sites([])
        } catch {
            return .unreadable
        }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: data),
              contents.version == Self.version, Self.isSound(contents.sites) else { return .unreadable }
        return .sites(contents.sites)
    }

    /// Every address is one the browser could have saved, each only once.
    private static func isSound(_ sites: [SavedSite]) -> Bool {
        sites.allSatisfy { site in site.url.flatMap(SavedSite.address(for:)) == site.address }
            && Set(sites.map(\.id)).count == sites.count
            && Set(sites.map(\.address)).count == sites.count
    }

    func save(_ sites: [SavedSite]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try PrivateFile.write(encoder.encode(Contents(version: Self.version, sites: sites)), to: url)
    }

    /// Moves a file that won't read out of the way, whole, and returns where it went.
    @discardableResult
    func setAside(now: Date = Date()) throws -> URL {
        let folder = url.deletingLastPathComponent()
        let stem = "saved_sites.unreadable-\(Int(now.timeIntervalSince1970))"
        var target = folder.appendingPathComponent("\(stem).json")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(stem)-\(n).json")
            n += 1
        }
        try FileManager.default.moveItem(at: url, to: target)
        PrivateFile.excludeFromBackup(target)
        return target
    }
}
