import SwiftUI

/// What goes ahead once the person agrees to drop what they filled in.
struct DiscardQuestion { let go: () -> Void }

extension View {
    /// Asks before `question` goes ahead.
    func asksToDiscard(_ question: Binding<DiscardQuestion?>, title: String) -> some View {
        confirmationDialog(title, isPresented: Binding(
            get: { question.wrappedValue != nil },
            set: { if !$0 { question.wrappedValue = nil } }
        ), titleVisibility: .visible, presenting: question.wrappedValue) { asked in
            Button("Discard", role: .destructive, action: asked.go)
            Button("Keep editing", role: .cancel) {}
        }
    }

    /// For a form in a sheet. With `changed`, a swipe down asks before
    /// `close`; the form's own Cancel and Back go through `leave(_:changed:_:)`.
    /// While `busy` (posting) a swipe does nothing. An untouched form closes.
    func asksBeforeClosing(_ question: Binding<DiscardQuestion?>, title: String, changed: Bool, busy: Bool = false,
                           close: @escaping () -> Void) -> some View {
        interactiveDismissDisabled(changed || busy)
            .asksBeforeSwipe(changed || busy) { if changed && !busy { question.wrappedValue = DiscardQuestion(go: close) } }
            .asksToDiscard(question, title: title)
    }
}

extension Binding where Value == DiscardQuestion? {
    /// Goes ahead, or asks first when that would drop something.
    func leave(changed: Bool, _ go: @escaping () -> Void) {
        if changed { wrappedValue = DiscardQuestion(go: go) } else { go() }
    }
}
