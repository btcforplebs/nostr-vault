import SwiftUI

extension View {
    /// For a form in a sheet over a page. On the Mac a page change (⌘1, a
    /// notification) with `changed` calls `ask`, which shows the form's own
    /// Discard question and, on Discard, closes the form and runs what it was
    /// handed. While `busy` (posting) the page stays.
    @ViewBuilder
    func holdsMacPage(changed: Bool, busy: Bool = false, ask: @escaping FormPageHold.Ask) -> some View {
        #if os(macOS)
        modifier(HoldsMacPage(changed: changed, busy: busy, ask: ask))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct HoldsMacPage: ViewModifier {
    let changed: Bool
    let busy: Bool
    let ask: FormPageHold.Ask
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: [changed, busy], initial: true) {
                if changed || busy {
                    FormPageHold.shared.hold(id, busy: busy, ask: ask)
                } else {
                    FormPageHold.shared.release(id)
                }
            }
            .onDisappear { FormPageHold.shared.release(id) }
    }
}

/// The Mac window's page. Changing it, from wherever, asks first while a form
/// over the page is filled in (`FormPageHold`).
@MainActor
@propertyWrapper
struct HeldPage<Page: Equatable>: DynamicProperty {
    @State private var page: Page

    init(wrappedValue: Page) { _page = State(initialValue: wrappedValue) }

    var wrappedValue: Page {
        get { page }
        nonmutating set {
            guard newValue != page else { return }
            let page = $page
            FormPageHold.shared.leave { page.wrappedValue = newValue }
        }
    }

    var projectedValue: Binding<Page> {
        Binding(get: { page }, set: { wrappedValue = $0 })
    }
}
#endif
