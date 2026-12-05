import SwiftUI

/// "Publish a song" under the Music tab's Nostr songs.
struct PublishSongButton: View {
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Label("Publish a song", systemImage: "music.note.list")
                .font(.appSystem(size: 14, weight: .semibold))
        }
        .buttonStyle(.bordered)
        .sheet(isPresented: $open) { NewSongView() }
    }
}
