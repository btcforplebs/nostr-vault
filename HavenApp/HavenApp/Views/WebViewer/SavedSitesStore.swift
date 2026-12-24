import Combine
import Foundation

/// The saved sites every browser on this device shows. Only the app's own
/// buttons reach it: the browser has no script handlers, so a page has no
/// way to it.
@MainActor
final class SavedSitesStore: ObservableObject {
    static let shared = SavedSitesStore()

    @Published private(set) var sites: [SavedSite] = []
    /// The file is there but won't read. Nothing is saved until the reader starts a new list.
    @Published private(set) var unreadable = false
    /// The last change didn't reach the disk, so the list is as it was.
    @Published var changeFailed = false

    private let file: SavedSitesFile

    init(file: SavedSitesFile = .standard) {
        self.file = file
        reload()
    }

    func reload() {
        switch file.load() {
        case .sites(let read):
            if sites != read { sites = read }
            if unreadable { unreadable = false }
        case .unreadable:
            sites = []
            unreadable = true
        }
    }

    func site(at address: String?) -> SavedSite? {
        address.flatMap { address in sites.first { $0.address == address } }
    }

    // MARK: - Changes

    /// Saves `address` (from `SavedSite.address(for:)`), or renames the one already there.
    @discardableResult
    func save(address: String, name: String) -> Bool {
        guard let url = URL(string: address), SavedSite.address(for: url) == address else { return false }
        return change { sites in
            if let at = sites.firstIndex(where: { $0.address == address }) {
                sites[at].name = Self.name(name, for: address)
            } else {
                sites.append(SavedSite(name: Self.name(name, for: address), address: address))
            }
        }
    }

    func rename(_ site: SavedSite, to name: String) {
        change { sites in
            guard let at = sites.firstIndex(where: { $0.id == site.id }) else { return }
            sites[at].name = Self.name(name, for: site.address)
        }
    }

    func remove(_ site: SavedSite) {
        change { $0.removeAll { $0.id == site.id } }
    }

    /// One place up (-1) or down (1).
    func move(_ site: SavedSite, by step: Int) {
        change { sites in
            guard let at = sites.firstIndex(where: { $0.id == site.id }), sites.indices.contains(at + step) else { return }
            sites.swapAt(at, at + step)
        }
    }

    /// A drag in the list: the rows at `from` go before the row at `to`.
    func move(from: IndexSet, to: Int) {
        let moved = from.map { sites[$0].id }
        let before = sites[..<to].map(\.id).filter { !moved.contains($0) }
        change { sites in
            let taken = sites.filter { moved.contains($0.id) }
            sites.removeAll { moved.contains($0.id) }
            let at = sites.lastIndex { before.contains($0.id) }.map { $0 + 1 } ?? 0
            sites.insert(contentsOf: taken, at: at)
        }
    }

    /// Keeps the file that won't read under another name and starts an empty list.
    func startNewList() {
        reload()
        guard unreadable else { return }
        do {
            try file.setAside()
            reload()
        } catch {
            changeFailed = true
        }
    }

    private static func name(_ text: String, for address: String) -> String {
        let name = SavedSite.cleanName(text)
        return name.isEmpty ? SavedSite.fallbackName(address: address) : name
    }

    /// Reads the file again first, so a file damaged since is never written over.
    @discardableResult
    private func change(_ edit: (inout [SavedSite]) -> Void) -> Bool {
        reload()
        guard !unreadable else { return false }
        var next = sites
        edit(&next)
        guard next != sites else { return true }
        do {
            try file.save(next)
            sites = next
            return true
        } catch {
            changeFailed = true
            return false
        }
    }
}
