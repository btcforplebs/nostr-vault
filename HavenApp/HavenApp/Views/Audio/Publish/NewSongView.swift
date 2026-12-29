import SwiftUI
import UniformTypeIdentifiers

/// The Audio sheet's Song form: publish a song as kind 36787 under your own
/// account (F4 design §1c, call 5), or edit one already out (same `d`, same
/// file). A new file goes to every public server in your list first.
/// Picking two or more files hands them to the Album form.
struct NewSongView: View {
    /// A song of yours to edit; nil for a new one.
    var editing: NostrTrack? = nil
    var onPickedMany: ([URL]) -> Void = { _ in }
    var onFinished: () -> Void = {}

    @ObservedObject private var config = ConfigService.shared
    @StateObject private var upload = AudioPublishService(blossom: BlossomService(configService: .shared, nostrService: .shared))
    @State private var title = ""
    @State private var artist = ""
    @State private var album = ""
    @State private var genre = ""
    @State private var notes = ""
    @State private var cover = ""
    @State private var coverUploading = false
    @State private var picking = false
    @State private var file: URL?
    @State private var audio: PublishedAudio?
    @State private var busy = false
    @State private var error: String?
    /// The account the form was opened as; it posts as no other.
    @State private var openedAs: PostingAccount.Lock?
    @State private var done = false
    @State private var splits: [SongZapSplit.Recipient] = []
    /// One per form: a second try replaces the first instead of adding a song.
    @State private var newD = MusicTrackBuilder.newD()
    /// The form as it opened.
    @State private var openedFields = Array(repeating: "", count: 6)
    @State private var openedSplits: [SongZapSplit.Recipient] = []

    private var fieldsNow: [String] { [title, artist, album, genre, notes, cover] }
    /// Typed, changed or uploaded, and not out yet.
    private var hasWork: Bool { !done && (file != nil || fieldsNow != openedFields || splits != openedSplits) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if done {
                Label(editing == nil ? "Your song is out." : "Your changes are out.", systemImage: "checkmark.circle")
                Button(editing == nil ? "Publish another" : "Done", action: onFinished)
                    .buttonStyle(.borderedProminent)
            } else {
                if editing == nil {
                    Button { picking = true } label: {
                        Label(file == nil ? "Choose audio files" : (file?.lastPathComponent ?? ""), systemImage: "music.note")
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    if file == nil {
                        Text("Pick more than one file to make an album.")
                            .font(.appSystem(size: 12)).foregroundColor(.secondary)
                    }
                    if !upload.order.isEmpty { AudioUploadRows(service: upload) }
                }
                TextField("Title", text: $title).textFieldStyle(.roundedBorder)
                TextField("Artist", text: $artist).textFieldStyle(.roundedBorder)
                TextField("Album (optional)", text: $album).textFieldStyle(.roundedBorder)
                TextField("Genre (optional)", text: $genre).textFieldStyle(.roundedBorder)
                TextField("Lyrics or notes (optional)", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
                    .textFieldStyle(.roundedBorder)
                PublishCoverPicker(url: $cover, uploading: $coverUploading)
                SongSplitEditor(recipients: $splits, owner: owner)
                Button(action: publishAsOpened) {
                    HStack { if busy { ProgressView().controlSize(.small) }; Text(editing == nil ? "Publish song" : "Save changes") }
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
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            if AudioPublishKind.forPick(count: urls.count, current: .song) == .album {
                onPickedMany(urls)
            } else {
                send(urls[0])
            }
        }
        .onAppear(perform: prefill)
        .onAppear { if openedAs == nil { openedAs = ModePostPublisher.lockAccount(configService: .shared) } }
    }

    private var problem: String? {
        if editing != nil {
            return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Give the song a title." : nil
        }
        return ShowPublishFlow.episodeProblem(title: title, hasFile: file != nil, uploaded: audio != nil)
    }

    private func prefill() {
        guard let t = editing, title.isEmpty else { return }
        title = t.title; artist = t.artist ?? ""; album = t.album ?? ""
        genre = t.genres.first ?? ""; notes = t.notes; cover = t.artworkURL?.absoluteString ?? ""
        let shared = SongZapSplit.recipients(tags: t.zapTags, author: t.pubkey)
        splits = SongZapSplit.isSplit(shared, author: t.pubkey) ? shared : []
        openedFields = fieldsNow
        openedSplits = splits
    }

    private var owner: String { config.activeAccountHexPubkey.lowercased() }

    private func send(_ picked: URL) {
        error = nil
        audio = nil
        guard let local = PickedAudioFile.copy(picked, prefix: "song") else {
            error = "Couldn't read that file."
            return
        }
        file = local
        if title.isEmpty { title = PickedAudioFile.title(picked) }
        busy = true
        Task {
            defer { busy = false }
            do {
                audio = try await upload.publish(file: local, servers: config.config.activeBlossomMirrors)
            } catch {
                self.error = PickedAudioFile.uploadMessage(error)
            }
        }
    }

    /// Only as the account the form was opened as: its files went up as that one.
    private func publishAsOpened() {
        do {
            if let openedAs { try ModePostPublisher.checkStill(openedAs) }
            publish()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func publish() {
        let fields = MusicTrackBuilder.Fields(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines), artist: artist.isEmpty ? nil : artist,
            album: album.isEmpty ? nil : album, image: cover.isEmpty ? nil : cover,
            genres: genre.isEmpty ? [] : [genre], notes: notes, trackNumber: editing?.trackNumber,
            zapTags: SongZapSplit.tags(splits, author: editing?.pubkey ?? owner))
        let template: AudioEventTemplate
        if let editing {
            guard let tags = OwnAudioLibrary.shared.tags[editing.address] else {
                error = "Couldn't find this song's event. Close and open the sheet again."
                return
            }
            template = MusicTrackBuilder.edited(tags: tags, fields: fields)
        } else {
            guard let audio else { return }
            template = MusicTrackBuilder.song(.init(d: newD, title: fields.title, artist: fields.artist,
                                                    album: fields.album, image: fields.image, audio: audio,
                                                    genres: fields.genres, notes: notes,
                                                    zapTags: fields.zapTags ?? []))
        }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            let result = await OwnAudioLibrary.shared.publish([template])
            if result.failed {
                error = editing == nil ? "Couldn't publish the song. Try again." : "Couldn't save the changes. Try again."
            } else {
                if let file { try? FileManager.default.removeItem(at: file) }
                done = true
            }
        }
    }
}
