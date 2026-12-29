import SwiftUI
import UniformTypeIdentifiers

/// The Audio sheet's Album form (UX plan item 4): album details, then an
/// ordered track list. Files upload one at a time; Publish sends one 36787
/// per track sharing the album, artist and cover, numbered in the order
/// shown. No album event (Logen 2026-12-06). Editing an album re-publishes
/// each song with its own `d`; tracks taken off get one deletion request.
struct AlbumPublishForm: View {
    var editing: OwnAudioGrouping.Album? = nil
    /// Files the Song form handed over (two or more picked there).
    var initialFiles: [URL] = []
    var onFinished: () -> Void = {}

    @ObservedObject private var config = ConfigService.shared
    @StateObject private var upload = AudioPublishService(blossom: BlossomService(configService: .shared, nostrService: .shared))
    @State private var details = AlbumPlan.Details()
    @State private var tracks: [AlbumTrackDraft] = []
    /// The album as it was when the form opened.
    @State private var opened = AlbumPlan.Opened()
    /// Local copies of new files, by track id, for retry and clean-up.
    @State private var files: [String: URL] = [:]
    @State private var queue: [String] = []
    @State private var uploading = false
    @State private var coverUploading = false
    @State private var picking = false
    @State private var busy = false
    @State private var error: String?
    /// The account the form was opened as; it posts as no other.
    @State private var openedAs: PostingAccount.Lock?
    @State private var done = false
    @State private var loaded = false
    @State private var openedDetails = AlbumPlan.Details()
    @State private var openedTracks: [AlbumTrackDraft] = []

    /// Typed, changed or uploaded, and not out yet.
    private var hasWork: Bool { !done && (details != openedDetails || tracks != openedTracks) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if done {
                Label(editing == nil ? "Your album is out." : "Your changes are out.", systemImage: "checkmark.circle")
                Button(editing == nil ? "Publish another" : "Done", action: onFinished)
                    .buttonStyle(.borderedProminent)
            } else {
                TextField("Album title", text: $details.title).textFieldStyle(.roundedBorder)
                TextField("Artist", text: $details.artist).textFieldStyle(.roundedBorder)
                TextField("Genre (optional)", text: $details.genre).textFieldStyle(.roundedBorder)
                PublishCoverPicker(url: $details.image, uploading: $coverUploading)
                trackList
                Button { picking = true } label: {
                    Label(tracks.isEmpty ? "Choose audio files" : "Add tracks", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                if uploading, !upload.order.isEmpty { AudioUploadRows(service: upload) }
                let problem = AlbumPlan.problem(details, tracks: tracks)
                Button(action: publishAsOpened) {
                    HStack {
                        if busy { ProgressView().controlSize(.small) }
                        Text(editing == nil ? "Publish album" : "Save album")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(problem != nil || busy || coverUploading)
                if let problem, !tracks.isEmpty || !details.title.isEmpty {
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
            if case .success(let urls) = result { add(urls) }
        }
        .onAppear(perform: prefill)
        .onAppear { if openedAs == nil { openedAs = ModePostPublisher.lockAccount(configService: .shared) } }
    }

    @ViewBuilder
    private var trackList: some View {
        if !tracks.isEmpty {
            Text("Tracks").font(.appSystem(size: 15, weight: .semibold)).padding(.top, 4)
            VStack(spacing: 0) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    AlbumTrackRow(number: index + 1, count: tracks.count, track: track,
                                  title: binding(for: track.id),
                                  onMove: { step in withAnimation(Motion.toggle) { tracks = AlbumPlan.move(tracks, index: index, by: step) } },
                                  onRemove: { remove(track.id) },
                                  onRetry: { retry(track.id) })
                        .disabled(busy)
                    if index < tracks.count - 1 { Divider() }
                }
            }
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
        }
    }

    private func binding(for id: String) -> Binding<String> {
        Binding(get: { tracks.first { $0.id == id }?.title ?? "" },
                set: { new in if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i].title = new } })
    }

    private func prefill() {
        guard !loaded else { return }
        loaded = true
        if let album = editing {
            details = AlbumPlan.Details(title: album.title, artist: album.artist ?? "",
                                        image: album.artworkURL?.absoluteString ?? "", genre: album.genre ?? "")
            let tags = OwnAudioLibrary.shared.tags
            tracks = album.tracks.compactMap { t in
                tags[t.address].map { AlbumTrackDraft.existing(d: t.d, title: t.title, tags: $0, content: t.notes) }
            }
            opened = AlbumPlan.Opened(details: details, tracks: tracks)
            if tracks.count != album.tracks.count {
                error = "Some songs on this album couldn't be read. Close and open the sheet again before saving."
            }
        }
        openedDetails = details
        openedTracks = tracks
        if !initialFiles.isEmpty { add(initialFiles) }
    }

    private func add(_ urls: [URL]) {
        error = nil
        for picked in urls {
            guard let local = PickedAudioFile.copy(picked, prefix: "album") else {
                error = "Couldn't read \(picked.lastPathComponent)."
                continue
            }
            let track = AlbumTrackDraft.new(title: PickedAudioFile.title(picked))
            files[track.id] = local
            tracks.append(track)
            queue.append(track.id)
        }
        drain()
    }

    /// Uploads queued tracks one at a time, so rows show one file's servers.
    private func drain() {
        guard !uploading, let id = queue.first else { return }
        queue.removeFirst()
        guard let local = files[id], tracks.contains(where: { $0.id == id }) else { return drain() }
        uploading = true
        let servers = config.config.activeBlossomMirrors
        Task {
            let outcome: AlbumTrackDraft.Upload
            do {
                outcome = .done(try await upload.publish(file: local, servers: servers))
            } catch {
                outcome = .failed(PickedAudioFile.uploadMessage(error))
            }
            if let i = tracks.firstIndex(where: { $0.id == id }) { tracks[i].upload = outcome }
            uploading = false
            drain()
        }
    }

    private func retry(_ id: String) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[i].upload = .uploading
        queue.append(id)
        drain()
    }

    private func remove(_ id: String) {
        tracks.removeAll { $0.id == id }
        queue.removeAll { $0 == id }
        if let f = files.removeValue(forKey: id) { try? FileManager.default.removeItem(at: f) }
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
        guard AlbumPlan.problem(details, tracks: tracks) == nil else { return }
        let gone = AlbumPlan.removed(before: opened.tracks, after: tracks)
        let library = OwnAudioLibrary.shared
        let account = library.owner
        guard editing.map({ $0.tracks.allSatisfy { $0.pubkey == account } }) ?? true else {
            error = ModePostPublisher.PublishError.accountChanged.localizedDescription
            return
        }
        let goneTracks = (editing?.tracks ?? []).filter { gone.contains($0.d) }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            if let editing {
                // The newest copies, in case a song changed elsewhere since the
                // form opened. Offline this keeps the copies already here.
                await library.load()
                tracks = AlbumPlan.rereading(tracks, latest: library.songs(editing.tracks))
            }
            guard library.owner == account else {
                error = ModePostPublisher.PublishError.accountChanged.localizedDescription
                return
            }
            // As sent: the form can be typed in while the songs go out.
            let (details, tracks) = (details, tracks)
            guard let templates = AlbumPlan.templates(details, tracks: tracks, opened: opened) else { return }
            let result = await library.publish(templates)
            guard !result.failed else {
                let landed = Set(result.sent.compactMap { e in e.tags.first { $0.count >= 2 && $0[0] == "d" }?[1] })
                opened.stopped(templates, landed: landed, details: details, tracks: tracks)
                error = "\(result.sent.count) of \(templates.count) songs went out. Tap again to send the rest."
                return
            }
            if !goneTracks.isEmpty {
                do { try await library.remove(goneTracks) } catch {
                    self.error = "The album is saved, but the removed tracks couldn't be deleted. Remove them from Yours."
                }
            }
            for f in files.values { try? FileManager.default.removeItem(at: f) }
            files = [:]
            done = true
        }
    }
}

/// One track: number, editable title, upload state, up/down, remove.
private struct AlbumTrackRow: View {
    let number: Int
    let count: Int
    let track: AlbumTrackDraft
    @Binding var title: String
    let onMove: (Int) -> Void
    let onRemove: () -> Void
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.appSystem(size: 13, weight: .semibold).monospacedDigit())
                .foregroundColor(.secondary)
                .frame(minWidth: 20, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Track \(number) title", text: $title).textFieldStyle(.roundedBorder)
                status
            }
            Button { onMove(-1) } label: { Image(systemName: "chevron.up").frame(width: 28, height: 28) }
                .buttonStyle(.borderless)
                .disabled(number == 1)
                .accessibilityLabel("Move track \(number) up")
            Button { onMove(1) } label: { Image(systemName: "chevron.down").frame(width: 28, height: 28) }
                .buttonStyle(.borderless)
                .disabled(number == count)
                .accessibilityLabel("Move track \(number) down")
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle").frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Take track \(number) off the album")
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var status: some View {
        switch track.upload {
        case .uploading?:
            HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Uploading") }
                .font(.appSystem(size: 11)).foregroundColor(.secondary)
        case .failed(let why)?:
            HStack(spacing: 6) {
                Label(why, systemImage: "exclamationmark.triangle").lineLimit(2)
                Button("Try again", action: onRetry).buttonStyle(.borderless)
            }
            .font(.appSystem(size: 11)).foregroundColor(.secondary)
        case .done?:
            Label("Uploaded", systemImage: "checkmark.circle").font(.appSystem(size: 11)).foregroundColor(.secondary)
        case nil:
            EmptyView()
        }
    }
}
