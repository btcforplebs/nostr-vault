import SwiftUI
import Combine

/// What the replies section draws from, built outside `body`. With the reply
/// sheet up, `body` re-ran on every keystroke, and each pass pooled up to
/// 10,000 notes, judged them all through the web gate and the spam check,
/// then filtered the pool again (Tidy 2026-12-11, nv-bugperf a595f3e0;
/// perf audit items 4 and 13). Now it is rebuilt when the notes change
/// (debounced) or when what it depends on changes, and `body` only reads it.
struct ThreadReplyPool {
    var inside: [FeedNote] = []
    var outside: [FeedNote] = []
    /// Of both, the ones a muted word hides (`MutedThreadFold`).
    var wordMuted: Set<String> = []
    /// The opened note and the notes above it, as found in memory.
    var context: [FeedNote] = []
    var isBuilt = false
}

/// Everything the pool depends on besides the notes in memory. A change in
/// any of them (a block, focusing another reply, a parent arriving) rebuilds
/// it at once; the notes themselves are debounced.
struct ThreadReplyPoolInputs: Equatable {
    let target: String
    let context: Set<String>
    let parents: Int
    let gate: WebGate.Web
    let always: Set<String>
}

extension NoteDetailView {
    /// How long the live feed settles before the pool is rebuilt.
    static let replyPoolDebounce: RunLoop.SchedulerTimeType.Stride = .milliseconds(250)

    var replyPoolInputs: ThreadReplyPoolInputs {
        ThreadReplyPoolInputs(target: replyTargetId, context: contextNoteIds, parents: parentNotes.count,
                              gate: replyGate, always: replyAlwaysShown)
    }

    func makeReplyPool() -> ThreadReplyPool {
        let all = allThreadNotes
        let split = threadReplySplit(in: all)
        let context = contextNoteIds
        return ThreadReplyPool(inside: split.inside, outside: split.outside, wordMuted: split.wordMuted,
                               context: all.filter { context.contains($0.id) }, isBuilt: true)
    }

    func rebuildReplyPool() {
        replyPool = makeReplyPool()
    }

    /// The pool `body` reads. Built inline only before the first rebuild.
    var currentReplyPool: ThreadReplyPool {
        replyPool.isBuilt ? replyPool : makeReplyPool()
    }

    /// Rebuilds the pool once the live feed and the parent cache have been
    /// quiet for a moment. Held in `cancellables`, so it ends with the page.
    func watchReplyPoolNotes() {
        let service = feedService
        Publishers.Merge(service.$notes.map { _ in () }, service.$parentNotesCache.map { _ in () })
            .debounce(for: Self.replyPoolDebounce, scheduler: RunLoop.main)
            .sink { _ in stage.whenResting { rebuildReplyPool() } }
            .store(in: &cancellables)
    }
}
