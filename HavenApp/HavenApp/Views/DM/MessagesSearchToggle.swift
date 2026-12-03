import SwiftUI

/// Messages search behind a magnifying glass at the top right (Logen
/// 2026-12-03): the field shows only once the glass is tapped, and goes
/// away again, cleared, when it is cancelled.
struct MessagesSearchButton: View {
    @Binding var shown: Bool
    var size: CGFloat = 16

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "magnifyingglass")
                .font(.appSystem(size: size, weight: .semibold))
                .foregroundColor(.accentText)
        }
        .help("Search names and messages")
        .accessibilityLabel(Text("Search"))
        .accessibilityIdentifier("messages.search")
    }
}

private struct MessagesSearchable: ViewModifier {
    @Binding var text: String
    @Binding var shown: Bool
    @State private var presented = false

    func body(content: Content) -> some View {
        if shown {
            content
                #if os(iOS)
                .searchable(text: $text, isPresented: $presented,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search names and messages")
                #else
                .searchable(text: $text, isPresented: $presented,
                            placement: .toolbar, prompt: "Search names and messages")
                #endif
                // Focus the field as it appears.
                .onAppear { DispatchQueue.main.async { presented = true } }
                // Cancel (or Escape) puts it away and clears it.
                .onChange(of: presented) { _, isOn in
                    if !isOn { text = ""; shown = false }
                }
        } else {
            content
        }
    }
}

extension View {
    func messagesSearch(text: Binding<String>, shown: Binding<Bool>) -> some View {
        modifier(MessagesSearchable(text: text, shown: shown))
    }
}
