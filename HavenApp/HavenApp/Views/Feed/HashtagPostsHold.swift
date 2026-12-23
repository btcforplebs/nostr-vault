import SwiftUI

/// Holds the Hashtags feed's posts still while something moves the list: a
/// finger, a fling, a fold, a jump. The feed's own lists do this in
/// `applyThreads`; this one gets its posts from `HashtagFeedModel`.
@MainActor
final class HashtagPostsHold<Note: ThreadGroupable>: ObservableObject {
    @Published private(set) var shown = HashtagPosts<Note>()

    private let stage: MotionStage
    /// Reads what there is to show now.
    private var read: () -> HashtagPosts<Note> = { HashtagPosts() }
    /// The section whose older page was asked for last.
    private var pagedSection: HashtagSection?
    private var isQueued = false
    private var isWaiting = false

    init(stage: MotionStage) { self.stage = stage }

    /// The posts, or something they are drawn from, changed. Taken once per
    /// run loop turn, however many came in it. `paging`: the section whose
    /// older page is on its way.
    func changed(paging: HashtagSection?, read: @escaping () -> HashtagPosts<Note>) {
        self.read = read
        if let paging { pagedSection = paging }
        guard !isQueued else { return }
        isQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isQueued = false
            take()
        }
    }

    /// Another layout or another hashtag: nothing on screen to keep still.
    func showNow(read: @escaping () -> HashtagPosts<Note>) {
        self.read = read
        shown = read()
    }

    private func take() {
        let new = read()
        guard !shown.isEmpty, !new.isEmpty, !stage.isResting else {
            shown = new
            return
        }
        if let pagedSection {
            var grown = shown
            if grown.addOlder(from: new, to: pagedSection) { shown = grown }
        }
        guard !isWaiting else { return }
        isWaiting = true
        // Whatever is there by then, once.
        stage.whenResting { [weak self] in
            guard let self else { return }
            isWaiting = false
            shown = read()
        }
    }
}
