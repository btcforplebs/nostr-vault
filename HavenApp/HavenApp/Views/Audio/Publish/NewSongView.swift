import SwiftUI
import UniformTypeIdentifiers

/// Publish a song as kind 36787 under your own account (F4 design §1c,
/// call 5): pick an audio file, it goes to every public server in your list,
/// then title, artist, album and art go out with it. The Music tab's
/// "From your follows" reads the same tags.
struct NewSongView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var config = ConfigService.shared
    @StateObject private var upload = AudioPublishService(blossom: BlossomService(configService: .shared, nostrService: .shared))
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var genre = ""
    @State private var notes = ""
    @State private var cover = ""
    @State private var picking = false
    @State private var file: URL?
    @State private var audio: PublishedAudio?
    @State private var busy = false
    @State private var error: String?
    @State private var done = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Publish a song")
                        .font(.appSystem(size: 22, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Close") { dismiss() }
                }
                if done {
                    Label("Your song is out.", systemImage: "checkmark.circle")
                } else {
                    Button { picking = true } label: {
                        Label(file == nil ? "Choose audio file" : (file?.lastPathComponent ?? ""), systemImage: "music.note")
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    if !upload.order.isEmpty { AudioUploadRows(service: upload) }
                    TextField("Title", text: $title).textFieldStyle(.roundedBorder)
                    TextField("Artist", text: $artist).textFieldStyle(.roundedBorder)
                    TextField("Album (optional)", text: $album).textFieldStyle(.roundedBorder)
                    TextField("Genre (optional)", text: $genre).textFieldStyle(.roundedBorder)
                    TextField("Lyrics or notes (optional)", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                        .textFieldStyle(.roundedBorder)
                    PublishCoverPicker(url: $cover)
                    let problem = ShowPublishFlow.episodeProblem(title: title, hasFile: file != nil, uploaded: audio != nil)
                    Button(action: publish) {
                        HStack { if busy { ProgressView().controlSize(.small) }; Text("Publish song") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(problem != nil || busy)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.appSystem(size: 13)).foregroundColor(.secondary)
                }
            }
            .padding(20)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { send(url) }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    private func send(_ picked: URL) {
        error = nil
        audio = nil
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("song-\(UUID().uuidString).\(picked.pathExtension)")
        do { try FileManager.default.copyItem(at: picked, to: local) } catch {
            self.error = "Couldn't read that file."
            return
        }
        file = local
        if title.isEmpty { title = picked.deletingPathExtension().lastPathComponent }
        busy = true
        Task {
            defer { busy = false }
            do {
                audio = try await upload.publish(file: local, servers: config.config.activeBlossomMirrors)
            } catch AudioPublishService.PublishError.noServer {
                error = "You have no public media server. Add one in Settings."
            } catch {
                self.error = "No public server took the file. Try again."
            }
        }
    }

    private func publish() {
        guard let audio else { return }
        let song = MusicTrackBuilder.Song(d: MusicTrackBuilder.newD(), title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                          artist: artist.isEmpty ? nil : artist, album: album.isEmpty ? nil : album,
                                          image: cover.isEmpty ? nil : cover, audio: audio,
                                          genres: genre.isEmpty ? [] : [genre], notes: notes)
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await PodcastPublisher.publishSong(song)
                if let file { try? FileManager.default.removeItem(at: file) }
                done = true
            } catch {
                self.error = "Couldn't publish the song. Try again."
            }
        }
    }
}
