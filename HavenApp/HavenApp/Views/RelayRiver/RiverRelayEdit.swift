import Foundation

/// One change to your relay lists from a river card or the +: looks the
/// published lists up, then saves through My Relays' own Save
/// (`RelayListSaver`). Until a lookup has settled nothing can be saved.
@MainActor
final class RiverRelayEdit: ObservableObject {
    enum Phase: Equatable { case checking, unchecked, ready, saving }

    @Published private(set) var phase = Phase.checking
    /// Why the last try saved nothing.
    @Published private(set) var refused: String?
    /// My Relays' question for an account with no list anywhere, until Publish.
    @Published private(set) var question: String?

    private let saver = RelayListSaver()

    /// The lists as published, once `phase` is ready.
    var state: RelayDraft.State? { phase == .ready || phase == .saving ? saver.draft : nil }
    var pinned: [String] { saver.pinned }
    var ownRelay: String { saver.ownRelay }
    var ownInboxes: [String] { saver.ownInboxes }

    func look() {
        phase = .checking
        saver.checking = true
        saver.lookUp { [weak self] in
            guard let self else { return }
            phase = saver.draft.map { RiverEdits.settled($0.published) } == true ? .ready : .unchecked
        }
    }

    /// The words are about what was typed or asked before.
    func forgetAnswer() {
        if refused != nil { refused = nil }
        if question != nil { question = nil }
    }

    /// `confirmed`: Publish was the answer to `question`. `done` runs once it is saved.
    func save(confirmed: Bool = false, _ change: (RelayDraft.State) -> RelayDraft.State, done: @escaping () -> Void) {
        guard phase == .ready, let before = saver.draft else { return }
        forgetAnswer()
        let next = change(before)
        guard RelayDraft.changeCount(next) > 0 else { return }
        let plan = saver.plan(for: next, confirmedNoList: confirmed)
        if let problem = RelaysPageLogic.fixProblem(next, plan: plan, ownRelay: ownRelay, ownInboxes: ownInboxes) {
            refused = problem
            return
        }
        if plan.asksNoList {
            question = RelaysPageLogic.Words.noListAsk(plan)
            return
        }
        phase = .saving
        saver.draft = next
        saver.save(confirmedNoList: confirmed) { [weak self] why in
            guard let why else { done(); return }
            guard let self else { return }
            // Nothing was changed: start again from what is out there now.
            saver.draft = before
            refused = why
            look()
        }
    }
}
