import SwiftUI
import UniformTypeIdentifiers

/// New episode for one of your shows (F4 P2-A): pick an audio file, it goes
/// to every public server in your list (rows per server), then title,
/// notes and art are signed as a kind 54 by the show key (or by you, for
/// an "as me" show). The publish
/// button waits until one public server has the file.
struct PodcastNewEpisodeView: View {
    let show: String
    let onBack: () -> Void
    /// Off in the Audio sheet, which has its own title.
    var showsHeader = true

    @ObservedObject private var config = ConfigService.shared
    @StateObject private var upload = AudioPublishService(blossom: BlossomService(configService: .shared, nostrService: .shared))
    @State private var title = ""
    @State private var about = ""
    @State private var notes = ""
    @State private var cover = ""
    @State private var coverUploading = false
    @State private var picking = false
    @State private var file: URL?
    @State private var audio: PublishedAudio?
    @State private var busy = false
    @State private var error: String?
    @State private var done = false
    /// One per form: a second try is the same episode.
    @State private var guid = PodcastEventBuilder.newGUID()

    /// What was sent and not confirmed yet.
    @State private var attempt = EpisodeAttempt()

    /// Typed or uploaded, and not out yet.
    private var hasWork: Bool { !done && (file != nil || !(title + about + notes + cover).isEmpty) }

    private var owner: String { config.activeAccountHexPubkey.lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeader {
                MusicBackButton(action: onBack)
                Text("New episode")
                    .font(.appSystem(size: 22, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
            }
            if done {
                Label("Episode is out.", systemImage: "checkmark.circle")
                Button(showsHeader ? "Back to the show" : "Publish another", action: onBack).buttonStyle(.borderedProminent)
            } else {
                fileRow
                if !upload.order.isEmpty { AudioUploadRows(service: upload) }
                TextField("Episode title", text: $title).textFieldStyle(.roundedBorder)
                TextField("Short description", text: $about).textFieldStyle(.roundedBorder)
                TextField("Show notes (markdown)", text: $notes, axis: .vertical)
                    .lineLimit(4...10)
                    .textFieldStyle(.roundedBorder)
                PublishCoverPicker(url: $cover, uploading: $coverUploading)
                let problem = ShowPublishFlow.episodeProblem(title: title, hasFile: file != nil, uploaded: audio != nil)
                Button(action: publish) {
                    HStack { if busy { ProgressView().controlSize(.small) }; Text("Publish episode") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(problem != nil || busy || coverUploading)
                if let problem, file != nil || !title.isEmpty {
                    Text(problem).font(.appSystem(size: 12)).foregroundColor(.secondary)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 13)).foregroundColor(.secondary)
            }
        }
        .preference(key: UnsentAudioWork.self, value: hasWork)
        .onAppear { attempt.discarded = false }
        .onDisappear {
            guard !done else { return }
            attempt.discarded = true
            if !attempt.publishing { Self.takeBack(attempt) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first { send(url) }
        }
    }

    private var fileRow: some View {
        HStack(spacing: 10) {
            Button { picking = true } label: {
                Label(file == nil ? "Choose audio file" : "Change file", systemImage: "waveform")
            }
            .buttonStyle(.bordered)
            .disabled(busy)
            if let file {
                Text(file.lastPathComponent).font(.appSystem(size: 13)).lineLimit(1)
            }
        }
    }

    /// Copies the picked file into our temp folder (the picker's link is
    /// only good while scoped) and starts the upload.
    private func send(_ picked: URL) {
        error = nil
        audio = nil
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("episode-\(UUID().uuidString).\(picked.pathExtension)")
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
            } catch AudioPublishService.PublishError.notAudio {
                error = "That file type can't be published as an episode."
            } catch AudioPublishService.PublishError.noServer {
                error = "You have no public media server. Add one in Settings."
            } catch {
                self.error = "No public server took the file. Try again."
            }
        }
    }

    /// Discarded after a try no relay confirmed: that try could still come out.
    private static func takeBack(_ attempt: EpisodeAttempt) {
        guard attempt.sent != nil else { return }
        Task {
            do { try await PodcastPublisher.takeBack(attempt) } catch {
                ErrorNotificationManager.shared.show("Couldn't take back the episode you discarded, so it may still come out.")
            }
        }
    }

    private func publish() {
        guard let audio else { return }
        error = nil
        let episode = PodcastEventBuilder.Episode(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines), description: about, notes: notes,
            image: cover.isEmpty ? nil : cover, audio: audio,
            publishedAt: Int64(Date().timeIntervalSince1970), guid: guid)
        busy = true
        attempt.publishing = true
        Task {
            defer { busy = false }
            do {
                defer {
                    attempt.publishing = false
                    if attempt.discarded { Self.takeBack(attempt) }
                }
                try await PodcastPublisher.publishEpisode(episode, showKey: show, owner: owner, attempt: attempt)
                if attempt.discarded { return }
                attempt.sent = nil
                if let file { try? FileManager.default.removeItem(at: file) }
                done = true
                await PodcastNostrShowLoader.shared.load(show, force: true)
            } catch PodcastPublisher.PublishError.notTaken {
                self.error = "No relay took the episode, so it isn't out yet. It is all still here. Try again."
            } catch {
                self.error = PodcastShowEditorView.message(error)
            }
        }
    }
}
