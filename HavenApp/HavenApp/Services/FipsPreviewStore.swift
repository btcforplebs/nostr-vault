import SwiftUI

/// What each `.fips` link's card shows. A link starts at "Tap to load", and
/// only `load(_:)`, called by the tap, reads the site. A loaded preview, its
/// picture too, stays in memory until the app quits: scrolling back shows it
/// again without another visit, and nothing is written about where the reader
/// has been.
@MainActor
final class FipsPreviewStore: ObservableObject {
    enum State {
        case loading
        case loaded(LinkPreviewMetadata, picture: Image?)
        case noPreview
        case unreachable
        case nodeOff(String)
    }

    /// The oldest go first past this many.
    static let maxKept = 60

    @Published private var states: [URL: State] = [:]
    /// Links with a state, oldest first.
    private var order: [URL] = []
    private var tasks: [URL: Task<Void, Never>] = [:]
    private let reader: FipsLinkPreview
    /// Low data loads no card picture.
    private let wantsPicture: () -> Bool
    private let decode: (Data) async -> Image?
    private var watch: NSObjectProtocol?

    init(reader: FipsLinkPreview, wantsPicture: @escaping () -> Bool, decode: @escaping (Data) async -> Image?) {
        self.reader = reader
        self.wantsPicture = wantsPicture
        self.decode = decode
        // "Load Link Previews" turned off stops what is on its way.
        watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopIfOff() }
        }
    }

    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    /// Nil: not asked for yet.
    func state(of url: URL) -> State? { FipsLinkPreview.site(for: url).flatMap { states[$0] } }

    /// The reader tapped the card. Nothing else may call this.
    func load(_ url: URL) {
        guard reader.enabled(), let site = FipsLinkPreview.site(for: url), tasks[site] == nil else { return }
        if case .loaded = states[site] { return }
        set(.loading, for: site)
        tasks[site] = Task { [weak self, reader] in
            let page = await reader.page(for: url)
            guard let self, !Task.isCancelled else { return }
            switch page {
            case .noPreview: self.set(.noPreview, for: site)
            case .unreachable: self.set(.unreachable, for: site)
            case .nodeOff(let why): self.set(.nodeOff(why), for: site)
            case .found(let metadata, let picture):
                // The words first: the picture can take a while.
                self.set(.loaded(metadata, picture: nil), for: site)
                if let picture, self.wantsPicture(), let data = await reader.picture(at: picture),
                   let image = await self.decode(data), !Task.isCancelled {
                    self.set(.loaded(metadata, picture: image), for: site)
                }
            }
            if !Task.isCancelled { self.tasks[site] = nil }
        }
    }

    private func stopIfOff() {
        guard !tasks.isEmpty, !reader.enabled() else { return }
        for (site, task) in tasks {
            task.cancel()
            if case .loading = states[site] {
                states[site] = nil
                order.removeAll { $0 == site }
            }
        }
        tasks = [:]
    }

    private func set(_ state: State, for site: URL) {
        if states[site] == nil { order.append(site) }
        states[site] = state
        while order.count > Self.maxKept, let old = order.first(where: { tasks[$0] == nil && $0 != site }) {
            order.removeAll { $0 == old }
            states[old] = nil
        }
    }
}
