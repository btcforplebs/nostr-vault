import SwiftUI

/// New show, or edit one of yours (F4 P2-A). New: details → a new show key
/// → keep a copy of it (`ShowKeyCopyStep`, Tron M2) → publish the show's
/// 10154/0/10002/10063 and add it to your 10064/10164. Edit keeps the
/// show's `podcast:guid`. Details are kept as a draft per show until the
/// show is out, so leaving at the copy step loses nothing.
struct PodcastShowEditorView: View {
    /// nil: a new show. Else the show key (hex) being edited.
    let editing: String?
    let onBack: () -> Void

    @ObservedObject private var config = ConfigService.shared
    @ObservedObject private var tabs = PodcastsTabState.shared
    @State private var title = ""
    @State private var about = ""
    @State private var cover = ""
    @State private var website = ""
    @State private var category = ""
    @State private var showKey: String?
    @State private var guid: String?
    @State private var step: ShowPublishFlow.Step = .details
    @State private var error: String?

    private var owner: String { config.activeAccountHexPubkey.lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MusicBackButton(action: onBack)
            Text(editing == nil ? "New show" : "Edit show")
                .font(.appSystem(size: 22, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            switch step {
            case .details: form
            case .keepCopy:
                if let showKey { ShowKeyCopyStep(show: showKey, title: title) { publish() } }
            case .publishing:
                HStack(spacing: 8) { ProgressView(); Text("Publishing your show…") }
            case .done:
                Label("Your show is out.", systemImage: "checkmark.circle")
                Button("Add the first episode") {
                    if let showKey { tabs.back(); tabs.open(.newEpisode(showKey)) }
                }
                .buttonStyle(.borderedProminent)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
        }
        .onAppear(perform: load)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Show name", text: $title).textFieldStyle(.roundedBorder)
            TextField("What it's about", text: $about, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
            PublishCoverPicker(url: $cover)
            TextField("Website (optional)", text: $website)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            TextField("Category, e.g. music (optional)", text: $category).textFieldStyle(.roundedBorder)
            Text("Your show gets its own Nostr key. You stay its host: your account lists it, so apps can check the claim.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
            Button(editing == nil ? "Create show" : "Save changes", action: save)
                .buttonStyle(.borderedProminent)
                .disabled(ShowPublishFlow.showProblem(title: title, image: cover, website: website) != nil)
            if let why = ShowPublishFlow.showProblem(title: title, image: cover, website: website), !title.isEmpty {
                Text(why).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
    }

    private var draft: PodcastEventBuilder.Show {
        PodcastEventBuilder.Show(title: title.trimmingCharacters(in: .whitespacesAndNewlines), description: about,
                                 image: cover.isEmpty ? nil : cover, websites: website.isEmpty ? [] : [website],
                                 owner: owner, guid: ShowPublishFlow.guid(existing: guid),
                                 categories: category.isEmpty ? [] : [category])
    }

    private func load() {
        guard let editing, showKey == nil else { return }
        showKey = editing
        if let saved = ShowDraftStore.draft(show: editing, owner: owner) {
            apply(saved)
        } else if let s = PodcastNostrShowLoader.shared.show(editing) {
            title = s.title ?? ""; about = s.summary ?? ""; cover = s.imageURL ?? ""
            website = s.website ?? ""; guid = s.guid
        }
    }

    private func apply(_ s: PodcastEventBuilder.Show) {
        title = s.title; about = s.description; cover = s.image ?? ""
        website = s.websites.first ?? ""; category = s.categories.first ?? ""; guid = s.guid
    }

    private func save() {
        error = nil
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
        step = ShowPublishFlow.afterCreate(isSafe: ShowKeySafetyStore.isSafe(show: showKey, owner: owner))
        if step == .publishing { publish() }
    }

    private func publish() {
        guard let showKey else { return }
        step = .publishing
        let d = draft
        Task {
            do {
                try await PodcastPublisher.publishShow(d, showKey: showKey, servers: config.config.activeBlossomMirrors)
                ShowDraftStore.clear(show: showKey, owner: owner)
                await PodcastNostrShowLoader.shared.load(showKey, force: true)
                step = .done
            } catch {
                self.error = Self.message(error)
                step = .details
            }
        }
    }

    static func message(_ error: Error) -> String {
        switch error as? PodcastPublisher.PublishError {
        case .listUnread?: return "Couldn't read your list of shows from your relays, so nothing was sent. Try again."
        case .show(.accountChanged)?: return "The account changed. Nothing was sent."
        case .show(.noKey)?: return "This show's key isn't on this device for this account."
        case .show(.refused(let why))?: return "Not sent: \(why)."
        default: return "Couldn't publish. Try again."
        }
    }
}
