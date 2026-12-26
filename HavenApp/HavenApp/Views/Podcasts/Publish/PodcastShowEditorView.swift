import SwiftUI

/// New show, or edit one of yours (F4 P2-A). New: details and who signs
/// it. "Publish as me" (default): the owner's signer sends the 10154 only.
/// "Separate show key": a new show key → keep a copy of it
/// (`ShowKeyCopyStep`, Tron M2) → publish the show's 10154/0/10002/10063.
/// Either way the show is added to your 10064/10164. Edit keeps the
/// show's `podcast:guid` and everything else the form doesn't show
/// (`PodcastShowOriginal`). Details are kept as a draft per show until the
/// show is out (a relay took each of its events), so leaving at the copy
/// step, or no relay taking it, loses nothing.
struct PodcastShowEditorView: View {
    /// nil: a new show. Else the show key (hex) being edited.
    let editing: String?
    let onBack: () -> Void
    /// In the Audio sheet: the new show is out, go on to its first episode.
    var onCreated: ((String) -> Void)? = nil

    @ObservedObject private var config = ConfigService.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @State private var title = ""
    @State private var about = ""
    @State private var cover = ""
    @State private var coverUploading = false
    @State private var website = ""
    @State private var category = ""
    @State private var showKey: String?
    @State private var guid: String?
    /// The show being edited, as it is out now.
    @State private var original: PodcastShowOriginal?
    @State private var loading = false
    /// The show couldn't be read, so there is nothing safe to edit.
    @State private var unread = false
    @State private var step: ShowPublishFlow.Step = .details
    @State private var error: String?
    @State private var signer: ShowPublishFlow.Signer = .asMe
    /// nil until the relay check answers.
    @State private var asMeSlot: ShowPublishFlow.AsMeSlot?

    /// The form as it opened (empty for a new show).
    @State private var opened = PodcastShowOriginal.Fields()
    @State private var leaving: DiscardQuestion?
    /// Filled in or changed. Past this step it is saved as a draft.
    private var hasWork: Bool {
        step == .details && [title, about, cover, website, category]
            != [opened.title, opened.description, opened.image, opened.website, opened.category]
    }

    private var owner: String { config.activeAccountHexPubkey.lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MusicBackButton { $leaving.leave(changed: hasWork, onBack) }
            Text(editing == nil ? "New show" : "Edit show")
                .font(.appSystem(size: 22, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            switch step {
            case .details:
                if loading || (editing != nil && showKey == nil) {
                    HStack(spacing: 8) { ProgressView(); Text("Loading your show…") }
                } else if unread {
                    Text("Couldn't load this show from your relays, so it can't be edited right now. Nothing has changed.")
                        .font(.appSystem(size: 14))
                    Button("Try again") { Task { await load() } }
                        .buttonStyle(.bordered)
                } else {
                    form
                }
            case .keepCopy:
                if let showKey { ShowKeyCopyStep(show: showKey, title: title) { publish() } }
            case .publishing:
                HStack(spacing: 8) { ProgressView(); Text("Publishing your show…") }
            case .done:
                Label("Your show is out.", systemImage: "checkmark.circle")
                if editing == nil {
                    Button("Add the first episode") {
                        if let showKey { AudioPublishSheetState.shared.open(.episode, show: showKey) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
        }
        .preference(key: UnsentAudioWork.self, value: hasWork)
        .asksToDiscard($leaving, title: editing == nil ? "Discard this show?" : "Discard your changes?")
        .task { await load() }
        .task { await checkAsMe() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Show name", text: $title).textFieldStyle(.roundedBorder)
            TextField("What it's about", text: $about, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
            PublishCoverPicker(url: $cover, uploading: $coverUploading)
            TextField("Website (optional)", text: $website)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            TextField("Category, e.g. music (optional)", text: $category).textFieldStyle(.roundedBorder)
            if editing == nil {
                // "As me" is the default; a separate key waits under More
                // options unless the account already is a show.
                if asMeSlot == .free {
                    DisclosureGroup("More options") { ShowSignerPicker(signer: $signer, slot: asMeSlot) }
                        .font(.appSystem(size: 13, weight: .semibold))
                } else {
                    ShowSignerPicker(signer: $signer, slot: asMeSlot)
                }
            }
            Button(editing == nil ? "Create show" : "Save changes", action: save)
                .buttonStyle(.borderedProminent)
                .disabled(coverUploading || ShowPublishFlow.showProblem(title: title, image: cover, website: website) != nil
                          || (editing == nil && asMeSlot == nil))
            if let why = ShowPublishFlow.showProblem(title: title, image: cover, website: website), !title.isEmpty {
                Text(why).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
    }

    private var draft: PodcastEventBuilder.Show {
        PodcastEventBuilder.Show(title: title.trimmingCharacters(in: .whitespacesAndNewlines), description: about,
                                 image: cover.isEmpty ? nil : cover, websites: website.isEmpty ? [] : [website],
                                 owner: owner, guid: original?.guid ?? ShowPublishFlow.guid(existing: guid),
                                 categories: category.isEmpty ? [] : [category], original: original)
    }

    private func load() async {
        guard let editing, !loading, showKey == nil || unread else { return }
        showKey = editing
        unread = false
        loading = true
        defer { loading = false }
        let saved = ShowDraftStore.draft(show: editing, owner: owner)
        let known = saved?.original != nil || PodcastNostrShowLoader.shared.hasDetails(editing)
        switch await PodcastShowDetails.load(show: editing, owner: owner, known: known, hasDraft: saved != nil) {
        case .found(let found):
            let resumed = saved.map(found.resuming)
            original = resumed?.original ?? found
            apply(resumed?.fields ?? found.opened)
        case .notOut:
            guard let saved else { return }
            apply(PodcastShowOriginal.fields(saved))
            guid = saved.guid
        case .unread:
            unread = true
        }
    }

    private func apply(_ f: PodcastShowOriginal.Fields) {
        title = f.title; about = f.description; cover = f.image
        website = f.website; category = f.category
        opened = f
    }

    /// New show: is the "as me" slot free? Default follows the answer.
    private func checkAsMe() async {
        guard editing == nil, asMeSlot == nil else { return }
        let slot = await PodcastPublisher.asMeSlot(owner)
        asMeSlot = slot
        signer = ShowPublishFlow.defaultSigner(slot)
    }

    private func save() {
        error = nil
        // The choice changed after a failed try: drop the other signer's key.
        if editing == nil, let k = showKey, ShowPublishFlow.isAsMe(show: k, owner: owner) != (signer == .asMe) {
            showKey = nil
        }
        if showKey == nil, signer == .asMe {
            guard asMeSlot == .free, !owner.isEmpty else { return }
            showKey = owner
        }
        if showKey == nil {
            guard let key = ShowSigner.create(owner: owner) else {
                error = "Couldn't make a key for the show. Nothing was saved."
                return
            }
            showKey = key
        }
        guard let showKey else { return }
        let d = draft
        guid = d.guid
        ShowDraftStore.save(d, show: showKey, owner: owner)
        let asMe = ShowPublishFlow.isAsMe(show: showKey, owner: owner)
        step = ShowPublishFlow.afterCreate(isSafe: asMe || ShowKeySafetyStore.isSafe(show: showKey, owner: owner))
        if step == .publishing { publish() }
    }

    private func publish() {
        guard let showKey else { return }
        step = .publishing
        var d = draft
        let isNew = editing == nil
        Task {
            if let opened = original {
                // The edits go on the newest copy, not over a change made elsewhere.
                guard let newest = await PodcastShowDetails.reread(opened, show: showKey, owner: d.owner) else {
                    self.error = "Couldn't read this show from your relays, so nothing was sent. Your changes are kept. Try again."
                    step = .details
                    return
                }
                d = newest.saving(d)
                original = d.original
                apply(PodcastShowOriginal.fields(d))
                ShowDraftStore.save(d, show: showKey, owner: d.owner)
            }
            do {
                try await PodcastPublisher.publishShow(d, showKey: showKey, servers: config.config.activeBlossomMirrors,
                                                       isNew: isNew)
                ShowDraftStore.clear(show: showKey, owner: owner)
                await PodcastNostrShowLoader.shared.load(showKey, force: true)
                if isNew, let onCreated { onCreated(showKey); return }
                step = .done
            } catch {
                self.error = Self.message(error)
                if case .asMeTaken? = error as? PodcastPublisher.PublishError {
                    // Someone (another device) made one meanwhile: switch over.
                    self.showKey = nil
                    asMeSlot = .taken
                    signer = .ownKey
                }
                step = .details
            }
        }
    }

    static func message(_ error: Error) -> String {
        switch error as? PodcastPublisher.PublishError {
        case .listUnread?: return "Couldn't read your list of shows from your relays, so nothing was sent. Try again."
        case .noRelayList?: return ListMerge.noRelayListMessage
        case .notTaken?: return "No relay took your show, so it isn't out yet. Your details are kept. Try again."
        case .asMeTaken?: return "Your account already is a show, so nothing was sent. Give this one its own key."
        case .show(.accountChanged)?: return "The account changed. Nothing was sent."
        case .listAccountChanged?: return "The account changed before your list of shows was updated. Switch back and try again."
        case .show(.noKey)?: return "This show's key isn't on this device for this account."
        case .show(.refused(let why))?: return "Not sent: \(why)."
        default: return "Couldn't publish. Try again."
        }
    }
}
