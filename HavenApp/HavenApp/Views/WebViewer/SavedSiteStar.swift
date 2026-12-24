import SwiftUI

/// The browser's star: empty saves the page on screen under a name, filled
/// renames or removes it. The address is taken when the star is tapped, so
/// a page that moves on while the question is up changes nothing.
struct SavedSiteStar: View {
    /// What the question on screen is about.
    private struct Question {
        let address: String
        let saved: SavedSite?
    }

    @ObservedObject var model: InAppBrowserModel
    @ObservedObject var store: SavedSitesStore
    /// The list can't be read: the list itself says so.
    var showList: () -> Void

    @State private var question: Question?
    @State private var asking = false
    @State private var name = ""

    var body: some View {
        let address = model.addressToSave
        let saved = store.site(at: address) != nil
        Button { ask(address) } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .foregroundStyle(saved ? Color.yellow : Color.primary)
                .browserBarTarget()
        }
        .disabled(address == nil)
        .opacity(address == nil ? 0.35 : 1)
        .keyboardShortcut("d", modifiers: .command)
        .accessibilityLabel(saved ? "Saved site" : "Save site")
        .accessibilityHint(saved ? "Renames or removes it" : "Adds this page to your saved sites")
        .alert(question?.saved == nil ? "Save site" : "Saved site", isPresented: $asking, presenting: question) { question in
            TextField("Name", text: $name)
            Button(question.saved == nil ? "Save" : "Rename") { store.save(address: question.address, name: name) }
            if let saved = question.saved {
                Button("Remove", role: .destructive) { store.remove(saved) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { question in
            Text(SavedSite(name: "", address: question.address).shownAddress)
        }
    }

    private func ask(_ address: String?) {
        guard let address else { return }
        store.reload()
        guard !store.unreadable else { return showList() }
        let saved = store.site(at: address)
        question = Question(address: address, saved: saved)
        name = saved?.name ?? SavedSite.suggestedName(title: model.webView.title, address: address)
        asking = true
    }
}

extension View {
    /// A 44-point target that doesn't make the browser's bottom bar taller.
    func browserBarTarget() -> some View {
        frame(width: 44, height: 44).contentShape(Rectangle()).padding(.vertical, -10)
    }
}
