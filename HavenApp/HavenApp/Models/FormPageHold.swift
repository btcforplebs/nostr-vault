import Foundation

/// A filled-in form in a sheet over a Mac page. The Go menu, a notification
/// or a pill can change the page or the account while the sheet is up, and the
/// sheet goes with its page, so whatever does that asks here first. Nothing
/// holds on iPhone and iPad.
@MainActor
final class FormPageHold {
    static let shared = FormPageHold()

    /// Shows the form's Discard question; the closure runs after Discard.
    typealias Ask = (_ go: @escaping () -> Void) -> Void

    private var form: (id: UUID, busy: Bool, ask: Ask)?

    /// `busy`: the form is posting; the page stays put until that ends.
    func hold(_ id: UUID, busy: Bool, ask: @escaping Ask) { form = (id, busy, ask) }

    /// The form closed or is empty again. Another form's hold stays.
    func release(_ id: UUID) {
        if form?.id == id { form = nil }
    }

    /// Goes ahead, or lets the form ask first.
    func leave(_ go: @escaping () -> Void) {
        guard let form else { return go() }
        guard !form.busy else { return }
        form.ask { [weak self] in
            self?.release(form.id)
            go()
        }
    }
}
