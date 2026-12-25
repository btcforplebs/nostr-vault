import SwiftUI

/// After a restore, merge or nuclear unfollow every relay refused: says so,
/// with Send again. The follow list also goes on being sent by itself.
struct UnsentListRow: View {
    let list: UnsentList
    let onSent: () -> Void
    @State private var result: UnsentList.SendAgain = .notSent
    @State private var sending = false

    var body: some View {
        Label(UnsentList.message(result, kind: list.event.kind), systemImage: "exclamationmark.triangle.fill")
            .foregroundColor(.orange)
            .onReceive(UnsentFollowLists.shared.settled) { settled in
                if settled.id == list.event.id { show(settled.result) }
            }
        if result != .replaced {
            Button(sending ? "Sending…" : "Send again") { Task { await send() } }
                .disabled(sending)
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        show(await NostrService.shared.sendAgain(list))
    }

    private func show(_ now: UnsentList.SendAgain) {
        result = now
        if now == .sent { onSent() }
    }
}
