import Foundation

/// A photo or video in a saved note draft that is on no public server yet, so
/// the draft's text has no link to it. (One already uploaded is in the text as
/// its link, and in the draft's `imeta` tags.)
struct DraftPhoto: Codable, Equatable {
    /// Names its file; the same for every save of one open composer.
    let id: UUID
    /// The file's type, as a UTType identifier.
    var type: String
    /// Where it sits in the draft's text, in UTF-16 units; nil is the end.
    var offset: Int?
    /// Picked from the vault: the file's name there. It isn't copied.
    var vaultFile: String?
    /// The link a vault pick already had.
    var link: String?
}

/// The files behind `DraftPhoto`, on this device only: one folder per draft,
/// named after the account so deleting the account takes them along.
final class DraftPhotoStore {
    static let shared = DraftPhotoStore(
        directory: DeletedNotesStore.defaultDirectory().appendingPathComponent("DraftPhotos", isDirectory: true))

    enum Source {
        case data(Data)
        case file(URL)
        /// Nothing to copy (picked from the vault).
        case none
    }

    private let directory: URL
    private let fm = FileManager.default

    init(directory: URL) {
        self.directory = directory
    }

    /// Makes the draft's photos exactly these. A file already there is left
    /// alone, so saving on every typing pause copies each photo once.
    /// False when one could not be written; the others are kept.
    @discardableResult
    func save(_ photos: [(photo: DraftPhoto, source: Source)], draftId: String, account: String) -> Bool {
        guard !photos.isEmpty else {
            delete(draftId: draftId)
            return true
        }
        // A switch while writing moves the draft to the other account.
        let folder = directory.appendingPathComponent("\(Self.safe(account))_\(Self.safe(draftId))", isDirectory: true)
        if let old = self.folder(of: draftId), old.lastPathComponent != folder.lastPathComponent {
            try? fm.moveItem(at: old, to: folder)
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var kept: [DraftPhoto] = []
        for (photo, source) in photos {
            let file = Self.file(of: photo, in: folder)
            switch source {
            case .none:
                kept.append(photo)
                continue
            case _ where fm.fileExists(atPath: file.path):
                break
            case .data(let data):
                try? data.write(to: file, options: .atomic)
            case .file(let original):
                // Under another name first: a half-copied video must not pass for the whole one.
                let part = file.appendingPathExtension("part")
                try? fm.removeItem(at: part)
                if (try? fm.copyItem(at: original, to: part)) != nil { try? fm.moveItem(at: part, to: file) }
            }
            if fm.fileExists(atPath: file.path) { kept.append(photo) }
        }
        // The list before the files it no longer names go.
        guard let list = try? JSONEncoder().encode(kept),
              (try? list.write(to: Self.list(in: folder), options: .atomic)) != nil else { return false }
        let names = Set(kept.map { Self.file(of: $0, in: folder).lastPathComponent } + [Self.listName])
        for item in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(item) {
            try? fm.removeItem(at: folder.appendingPathComponent(item))
        }
        return kept.count == photos.count
    }

    /// The draft's photos, each with its file (nil for a vault pick, or one
    /// that is gone).
    func photos(draftId: String) -> [(photo: DraftPhoto, file: URL?)] {
        guard let folder = folder(of: draftId),
              let data = try? Data(contentsOf: Self.list(in: folder)),
              let photos = try? JSONDecoder().decode([DraftPhoto].self, from: data) else { return [] }
        return photos.map { photo in
            let file = Self.file(of: photo, in: folder)
            return (photo, fm.fileExists(atPath: file.path) ? file : nil)
        }
    }

    func delete(draftId: String) {
        if let folder = folder(of: draftId) { try? fm.removeItem(at: folder) }
    }

    private func folder(of draftId: String) -> URL? {
        let suffix = "_\(Self.safe(draftId))"
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.first { $0.hasSuffix(suffix) }.map { directory.appendingPathComponent($0, isDirectory: true) }
    }

    private static let listName = "photos.json"
    private static func list(in folder: URL) -> URL { folder.appendingPathComponent(listName) }
    private static func file(of photo: DraftPhoto, in folder: URL) -> URL { folder.appendingPathComponent(photo.id.uuidString) }
    /// A draft's id can come from a relay: never let it name a path.
    private static func safe(_ name: String) -> String {
        name.isEmpty ? "none" : String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
    }
}
