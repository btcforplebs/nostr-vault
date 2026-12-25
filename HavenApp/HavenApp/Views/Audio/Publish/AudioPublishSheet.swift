import SwiftUI

/// "Publish audio" (RESEARCH/NV_AUDIO_PUBLISH_UX_2026_12_06.md): Song,
/// Album or Episode, then Yours, where anything you've put out can be
/// edited or removed. Any entry point opens it through
/// `AudioPublishSheetState`. Android/web twins: same three segments in the
/// same order, then Yours.
struct AudioPublishSheet: View {
    /// What was asked for while a form still held unsent work.
    private struct Leaving { let go: () -> Void }

    let request: AudioPublishRequest

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var state = AudioPublishSheetState.shared
    @State private var kind: AudioPublishKind = .song
    /// Bumped to start a fresh form (after an edit is picked or one is done).
    @State private var formID = UUID()
    @State private var editingSong: NostrTrack?
    @State private var editingAlbum: OwnAudioGrouping.Album?
    /// Files picked on the Song form, two or more: the Album form takes them.
    @State private var albumFiles: [URL] = []
    /// Episode: the show picked from Yours (else the request's).
    @State private var episodeShow: String?
    @State private var hasWork = false
    @State private var leaving: Leaving?

    private static let yoursAnchor = "audioPublish.yours"
    private static let topAnchor = "audioPublish.top"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header.id(Self.topAnchor)
                    Picker("What to publish", selection: Binding(get: { kind }, set: { new in if new != kind { leave { kind = new } } })) {
                        ForEach(AudioPublishKind.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("What to publish")
                    form.id(formID)
                    Divider().padding(.vertical, 4)
                    AudioYoursSection(onEditSong: { track in leave { edit { editingSong = track; kind = .song } } },
                                      onEditAlbum: { album in leave { edit { editingAlbum = album; kind = .album } } },
                                      onNewEpisode: { show in leave { edit { episodeShow = show; kind = .episode } } })
                        .id(Self.yoursAnchor)
                }
                .padding(20)
            }
            .onAppear {
                kind = request.kind ?? state.lastKind
                episodeShow = request.show
                if request.yours {
                    DispatchQueue.main.async { withAnimation { proxy.scrollTo(Self.yoursAnchor, anchor: .top) } }
                }
            }
            .onChange(of: kind) { _, new in
                state.lastKind = new
                // Switching segment leaves an edit: the other forms start new.
                if new != .song { editingSong = nil }
                if new != .album { editingAlbum = nil; albumFiles = [] }
            }
            .onChange(of: formID) { _, _ in withAnimation { proxy.scrollTo(Self.topAnchor, anchor: .top) } }
        }
        .onPreferenceChange(UnsentAudioWork.self) { new in
            MainActor.assumeIsolated { hasWork = new }
        }
        .interactiveDismissDisabled(hasWork)
        .confirmationDialog("Discard what you haven't published?",
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible, presenting: leaving) { leaving in
            Button("Discard", role: .destructive, action: leaving.go)
            Button("Keep editing", role: .cancel) {}
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 640)
        #endif
    }

    /// Goes ahead, or asks first when that would drop unsent work.
    private func leave(_ go: @escaping () -> Void) {
        if hasWork { leaving = Leaving(go: go) } else { go() }
    }

    private var header: some View {
        HStack {
            Text(title)
                .font(.appSystem(size: 22, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Close") { leave { dismiss() } }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var title: String {
        if editingSong != nil { return "Edit song" }
        if editingAlbum != nil { return "Edit album" }
        return "Publish audio"
    }

    @ViewBuilder
    private var form: some View {
        switch kind {
        case .song:
            NewSongView(editing: editingSong, onPickedMany: { urls in edit { albumFiles = urls; kind = .album } },
                        onFinished: { edit { editingSong = nil } })
        case .album:
            AlbumPublishForm(editing: editingAlbum, initialFiles: albumFiles,
                             onFinished: { edit { editingAlbum = nil; albumFiles = [] } })
        case .episode:
            EpisodePublishForm(initialShow: episodeShow, startWithNewShow: request.newShow && episodeShow == nil)
        }
    }

    /// Changes what the form edits and starts it fresh. Files handed over
    /// from Song belong to one new album only: any other change drops them.
    private func edit(_ change: () -> Void) {
        albumFiles = []
        change()
        formID = UUID()
    }
}

/// A publish form says whether it holds anything typed or uploaded that isn't out yet.
struct UnsentAudioWork: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
