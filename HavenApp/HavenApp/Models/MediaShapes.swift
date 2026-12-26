import SwiftUI

/// The shape (width / height) of every picture and clip drawn, this session
/// and before (`MediaShapeStore`). A row that scrolls off and back, or a line
/// that opens into its post, takes its final height on the first frame
/// instead of when the file has loaded.
@MainActor
final class MediaShapes {
    /// The app delegates touch this at launch, so the saved shapes are read
    /// before the feed draws.
    static let shared = MediaShapes(store: MediaShapeStore.defaultFile.map(MediaShapeStore.init))
    private var ratios: [URL: CGFloat] = [:]
    private var saved = SavedMediaShapes()
    private let store: MediaShapeStore?
    private let saveDelay: Duration
    /// Reads what earlier sessions saved. A save waits for it, so a new shape
    /// never replaces the whole file. After `forget()`, the file's removal.
    private(set) var loading: Task<Void, Never>?
    /// The save waiting for its moment, then the one being written.
    private(set) var saving: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    init(store: MediaShapeStore? = nil, saveDelay: Duration = .seconds(2)) {
        self.store = store
        self.saveDelay = saveDelay
        guard let store else { return }
        loading = Task { [weak self] in
            let before = await store.load()
            guard let self, !Task.isCancelled else { return }
            self.saved = self.saved.merging(before)
        }
    }

    subscript(url: URL) -> CGFloat? {
        get { ratios[url] ?? saved.ratio(for: url).map { CGFloat($0) } }
        set {
            guard let newValue, newValue > 0, newValue.isFinite, ratios[url] != newValue else { return }
            ratios[url] = newValue
            guard store != nil else { return }
            saved.store(Double(newValue), for: url)
            scheduleSave()
        }
    }

    /// One write a moment after the first new shape, so a screenful is one
    /// write and a long scroll still saves as it goes.
    private func scheduleSave() {
        guard let store, saving == nil else { return }
        saving = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            // Checked before each wait: `forget()` waits for this task, so
            // once cancelled it must not wait for `forget()`.
            guard let self, !Task.isCancelled else { return }
            await self.loading?.value
            await self.writing?.value
            guard !Task.isCancelled else { return }
            self.writing = self.saving
            self.saving = nil
            await store.save(self.saved)
        }
    }

    /// Delete Account: forgets every shape and removes the file. A load or
    /// save under way is waited out first, so neither brings anything back,
    /// and a picture drawn later saves only itself.
    func forget() {
        ratios = [:]
        saved = SavedMediaShapes()
        guard let store else { return }
        let running = [loading, saving, writing]
        running.forEach { $0?.cancel() }
        saving = nil
        writing = nil
        loading = Task {
            for task in running { await task?.value }
            await store.remove()
        }
    }
}

/// The promise that a picture doesn't change shape while it is on screen: the
/// first answer for each is kept. A picture nothing is known about yet gets a
/// 4:3 box and is fitted inside it when it lands (Logen 12-22: no late
/// resize); it has its own shape the next time it is drawn fresh. A picture in
/// a post holds its own (`FeedMediaView`); an opened post holds all of its.
final class HeldMediaShapes {
    static let unknown: CGFloat = 4 / 3
    private var held: [URL: CGFloat] = [:]

    /// `known` is only worked out the first time.
    func ratio(for url: URL, known: @autoclosure () -> CGFloat?) -> CGFloat {
        if let ratio = held[url] { return ratio }
        let ratio = known().flatMap { SavedMediaShapes.isShape(Double($0)) ? $0 : nil } ?? Self.unknown
        held[url] = ratio
        return ratio
    }

    /// Links whose file type wasn't known when they were first drawn. What
    /// they turn out to be stays in the box they waited in.
    private var waited: Set<URL> = []
    func waitForType(of url: URL) { waited.insert(url) }
    func waitedForType(of url: URL) -> Bool { waited.contains(url) }
}

/// Where a picture of `ratio` sits when fitted whole in a box: a tap on the
/// empty space beside it is the post's, not the picture's (Logen 12-08).
/// Without a ratio, the whole box.
struct FittedPictureShape: Shape {
    var ratio: CGFloat?

    func path(in box: CGRect) -> Path {
        guard let ratio, ratio > 0, ratio.isFinite, box.width > 0, box.height > 0 else { return Path(box) }
        let width = min(box.width, box.height * ratio), height = min(box.height, box.width / ratio)
        return Path(CGRect(x: box.midX - width / 2, y: box.midY - height / 2, width: width, height: height))
    }
}

private struct HeldMediaShapesKey: EnvironmentKey {
    static let defaultValue: HeldMediaShapes? = nil
}

extension EnvironmentValues {
    /// Set inside a post a tap opened; nil where a row may still find its shape.
    var heldMediaShapes: HeldMediaShapes? {
        get { self[HeldMediaShapesKey.self] }
        set { self[HeldMediaShapesKey.self] = newValue }
    }
}

/// The shapes held for the post that is open in a list, kept by the list: a
/// thread's card is built anew when a missing parent gives it another root,
/// and the open post in it keeps its shapes. Let go when the post closes, so
/// the next opening has the real ones.
@MainActor
final class OpenPostShapes {
    private var held: [String: HeldMediaShapes] = [:]

    func shapes(for noteId: String) -> HeldMediaShapes {
        if let shapes = held[noteId] { return shapes }
        let shapes = HeldMediaShapes()
        held[noteId] = shapes
        return shapes
    }

    /// `openNoteId` is the open post now; nil when none is.
    func opened(_ openNoteId: String?) {
        held = held.filter { $0.key == openNoteId }
    }
}

/// Holds the shapes of everything inside for as long as it is on screen, or
/// for as long as its list keeps them (`kept`).
struct HoldsMediaShapes<Content: View>: View {
    var holds = true
    var kept: HeldMediaShapes?
    @ViewBuilder let content: Content
    @State private var shapes = HeldMediaShapes()

    var body: some View {
        content.environment(\.heldMediaShapes, holds ? kept ?? shapes : nil)
    }
}
