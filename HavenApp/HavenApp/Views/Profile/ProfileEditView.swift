import SwiftUI
#if os(iOS)
import PhotosUI
#endif

// MARK: - ProfileEditView

struct ProfileEditView: View {
    @Environment(\.dismiss) private var dismiss
    var onDismiss: (() -> Void)? = nil
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService

    let existing: FeedProfile
    /// Unsaved fields from an autosave that failed, by kind-0 key, laid over
    /// `existing` when the form opens so nothing typed is lost.
    var draft: [String: String]? = nil
    let onSave: (FeedProfile) -> Void
    /// Save closes the sheet once the profile is signed and sent;
    /// this runs if no relay then accepts it, with what the page showed
    /// before and what was typed.
    var onRefused: ((_ shownBefore: FeedProfile?, _ edited: [String: String]) -> Void)? = nil
    /// The changes were discarded, `draft` included.
    var onDiscard: (() -> Void)? = nil

    #if os(iOS)
    @State private var pickedPicture: PhotosPickerItem?
    @State private var pickedBanner: PhotosPickerItem?
    #endif
    @State private var uploading: UploadTarget?
    @State private var uploadError: String?
    enum UploadTarget { case picture, banner }

    @State private var displayName: String = ""
    @State private var name: String = ""
    @State private var about: String = ""
    @State private var pictureURL: String = ""
    @State private var bannerURL: String = ""
    @State private var nip05: String = ""
    @State private var website: String = ""

    @State private var isSaving = false
    /// The save under way, so Cancel stops it too.
    @State private var saveTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var confirmingDiscard = false
    /// Where the Mac goes once the changes are discarded (MacPageHold).
    @State private var goAfterDiscard: (() -> Void)?
    /// What the form showed when opened, by kind-0 key: a save applies only fields changed from it.
    @State private var initialFields: [String: String] = [:]
    /// The account that was active when the form loaded. Save refuses to
    /// publish if that is not `existing.pubkey` or no longer the active one.
    @State private var loadedForPubkey = ""

    private var hasChanges: Bool {
        ProfileEditView.hasChanges(initial: initialFields, edited: formFields())
    }

    var body: some View {
        platformContainer {
            VStack(spacing: 0) {
                saveHeader

                // Above the scroll view: at the form's end it was out of sight.
                if let err = errorMessage {
                    Text(err)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                ScrollView {
                    VStack(spacing: 0) {
                        bannerBlock

                        previewBlock

                        divider

                        fieldGroup(title: "IDENTITY") {
                            field(label: "Display Name", text: $displayName, placeholder: "Satoshi Nakamoto")
                            fieldDivider
                            field(label: "Username", text: $name, placeholder: "satoshi")
                            fieldDivider
                            field(label: "NIP-05", text: $nip05, placeholder: "you@domain.com", keyboardKind: .emailLike)
                        }

                        divider

                        fieldGroup(title: "BIO") {
                            multilineField(label: "About", text: $about, placeholder: "Tell people about yourself…")
                        }

                        divider

                        fieldGroup(title: "MEDIA") {
                            #if os(iOS)
                            photoPickers
                            fieldDivider
                            #endif
                            field(label: "Picture URL", text: $pictureURL, placeholder: "https://…", keyboardKind: .urlLike)
                            fieldDivider
                            field(label: "Banner URL", text: $bannerURL, placeholder: "https://…", keyboardKind: .urlLike)
                            fieldDivider
                            field(label: "Website", text: $website, placeholder: "yourdomain.com", keyboardKind: .urlLike)
                        }

                        // The lightning address (lud16) is edited on the Wallet
                        // screen (WalletLightningAddressCard), Logen 2026-12-14.
                        // Leaving it out of the form keeps the relays' value.

                        Spacer(minLength: 32)
                    }
                }
            }
        }
        .onAppear { loadFromExisting() }
        // The cached profile can be an older kind 0 than the relays hold:
        // the newest replaces the form while nothing has been typed.
        .task {
            let opened = existing.metadataCreatedAt ?? 0
            guard let newest = await nostrService.refreshNewestProfile(existing.pubkey),
                  (newest.metadataCreatedAt ?? 0) > opened, draft == nil, !hasChanges else { return }
            applyFields(ProfileEditView.fields(of: newest))
            initialFields = formFields()
        }
        // Only Save publishes, so a swipe down asks too while there is
        // anything to lose.
        .asksBeforeSwipe(hasChanges || isSaving || uploading != nil, ask: leave)
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { onDiscard?(); close(); goAfterDiscard?() }
            Button("Keep Editing", role: .cancel) {}
        }
        .holdsMacPage(changed: hasChanges || isSaving || uploading != nil) { go in
            goAfterDiscard = go
            confirmingDiscard = true
        }
        #if os(iOS)
        .onChange(of: pickedPicture) { _, item in upload(item, to: .picture) }
        .onChange(of: pickedBanner) { _, item in upload(item, to: .banner) }
        #endif
    }

    @ViewBuilder
    private func platformContainer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS)
        content()
            .frame(minWidth: 480, minHeight: 600)
            .background(Color.platformWindowBackground)
        #else
        content()
            .background(Color.platformWindowBackground.ignoresSafeArea())
        #endif
    }

    private var saveHeader: some View {
        HStack {
            Button("Cancel", action: leave)
                .foregroundColor(.secondary)
                .keyboardShortcut(.cancelAction)

            Spacer()

            Text("Edit Profile")
                .font(.appSystem(size: 15, weight: .semibold))

            Spacer()

            Button(action: save) {
                if isSaving {
                    ProgressView()
                        .scaleEffect(0.7)
                        .tint(Color.havenPurple)
                } else {
                    Text("Save")
                        .font(.appSystem(size: 13, weight: .semibold))
                        .foregroundColor(.accentText)
                }
            }
            .disabled(isSaving || uploading != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.platformControlBackground)
        .overlay(
            Rectangle()
                .fill(Color.platformSeparator.opacity(0.5))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    /// The Banner URL, previewed at the 3:1 shape profiles draw it in.
    /// Hidden until the field holds a URL.
    @ViewBuilder
    private var bannerBlock: some View {
        if let url = URL(string: bannerURL.trimmingCharacters(in: .whitespaces)), url.scheme != nil {
            // The image sits in an overlay so a wide photo can't widen the row.
            Rectangle()
                .fill(Color.havenPurple.opacity(0.12))
                .aspectRatio(3, contentMode: .fit)
                .overlay {
                    CachedAsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ProgressView().tint(.havenPurple)
                    }
                }
                .clipped()
                .accessibilityLabel("Banner preview")
        }
    }

    private var previewBlock: some View {
        HStack(spacing: 14) {
            AvatarView(url: URL(string: pictureURL), pubkey: existing.pubkey, size: 56)
                .overlay(Circle().stroke(Color.havenPurple.opacity(0.35), lineWidth: 1.5))

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName.isEmpty ? (name.isEmpty ? "Unnamed" : name) : displayName)
                    .font(.appSystem(size: 17, weight: .bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                if !nip05.isEmpty {
                    Text(nip05)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                if !about.isEmpty {
                    Text(about)
                        .font(.appSystem(size: 12))
                        .foregroundColor(.primary.opacity(0.75))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.platformSeparator.opacity(0.5))
            .frame(height: 0.5)
            .padding(.vertical, 8)
    }

    private var fieldDivider: some View {
        Rectangle()
            .fill(Color.platformSeparator.opacity(0.4))
            .frame(height: 0.5)
            .padding(.leading, 16)
    }

    private func fieldGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.appSystem(size: 10, weight: .heavy))
                .tracking(0.7)
                .foregroundColor(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            content()
        }
    }

    enum KeyboardKind { case `default`, urlLike, emailLike }

    @ViewBuilder
    private func field(label: String, text: Binding<String>, placeholder: String, keyboardKind: KeyboardKind = .default) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.appSystem(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 100, alignment: .leading)

            TextField(placeholder, text: text)
                .font(.appSystem(size: 13))
                .textFieldStyle(.plain)
                .modifier(KeyboardModifier(kind: keyboardKind))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func multilineField(label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.appSystem(size: 11, weight: .semibold))
                .foregroundColor(.secondary)

            ZStack(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.appSystem(size: 13))
                        .foregroundColor(.secondary.opacity(0.6))
                        .padding(.top, 8)
                        .padding(.leading, 6)
                }
                #if os(iOS)
                TextEditor(text: text)
                    .font(.appSystem(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 90)
                #else
                TextEditor(text: text)
                    .font(.appSystem(size: 13))
                    .frame(minHeight: 90)
                #endif
            }
            .padding(6)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(6)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func loadFromExisting() {
        applyFields(ProfileEditView.fields(of: existing))
        initialFields = formFields()
        loadedForPubkey = nostrService.activeHexPubkey
        if let draft { applyFields(draft) }
    }

    private func applyFields(_ fields: [String: String]) {
        for (key, value) in fields {
            switch key {
            case ProfileMetadataMerge.displayName: displayName = value
            case ProfileMetadataMerge.name: name = value
            case ProfileMetadataMerge.about: about = value
            case ProfileMetadataMerge.picture: pictureURL = value
            case ProfileMetadataMerge.banner: bannerURL = value
            case ProfileMetadataMerge.nip05: nip05 = value
            case ProfileMetadataMerge.website: website = value
            default: break
            }
        }
    }

    /// The form's fields as `profile` holds them.
    static func fields(of profile: FeedProfile) -> [String: String] {
        [
            ProfileMetadataMerge.displayName: profile.displayName ?? "",
            ProfileMetadataMerge.name: profile.name ?? "",
            ProfileMetadataMerge.about: profile.about ?? "",
            ProfileMetadataMerge.picture: profile.pictureURL?.absoluteString ?? "",
            ProfileMetadataMerge.banner: profile.bannerURL?.absoluteString ?? "",
            ProfileMetadataMerge.nip05: profile.nip05 ?? "",
            ProfileMetadataMerge.website: profile.website ?? "",
        ]
    }

    private func formFields() -> [String: String] {
        [
            ProfileMetadataMerge.displayName: displayName,
            ProfileMetadataMerge.name: name,
            ProfileMetadataMerge.about: about,
            ProfileMetadataMerge.picture: pictureURL,
            ProfileMetadataMerge.banner: bannerURL,
            ProfileMetadataMerge.nip05: nip05,
            ProfileMetadataMerge.website: website,
        ]
    }

    private func save() {
        errorMessage = nil
        isSaving = true
        let edited = formFields()
        let initial = initialFields
        let shownBefore = nostrService.profiles[existing.pubkey]
        let onRefused = onRefused
        let loadedFor = loadedForPubkey

        saveTask = Task {
            switch await ProfileEditView.publish(nostrService: nostrService, existing: existing,
                                                 formLoadedFor: loadedFor,
                                                 initial: initial, edited: edited,
                                                 onRefused: { onRefused?(shownBefore, edited) }) {
            case .success(let updated):
                onSave(updated)
                isSaving = false
                performDismiss()
            case .failure(let failure):
                errorMessage = failure.message
                isSaving = false
            }
        }
    }

    struct SaveFailure: Error { let message: String }

    /// True when a field differs from what the form showed, ignoring the
    /// spaces and newlines a save trims anyway.
    static func hasChanges(initial: [String: String], edited: [String: String]) -> Bool {
        edited.contains { key, value in
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                != (initial[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// `existing` with the changed fields applied, for showing an edit before
    /// the relays have it.
    static func preview(_ existing: FeedProfile, initial: [String: String], edited: [String: String]) -> FeedProfile {
        let shown = initial.filter { !$0.value.isEmpty }.mapValues { $0 as Any }
        return profile(existing, from: ProfileMetadataMerge.merge(base: shown, initial: initial, edited: edited))
    }

    /// Publishes the changed fields as `existing`'s new kind 0 and returns the
    /// profile it describes. Success means signed and sent; `onRefused` runs
    /// later, on the main thread, if every relay then turns it down or never
    /// answers. `formLoadedFor` is the account active when the form opened.
    static func publish(nostrService: NostrService, existing: FeedProfile, formLoadedFor: String,
                        initial: [String: String], edited: [String: String],
                        onRefused: (@MainActor () -> Void)? = nil) async -> Result<FeedProfile, SaveFailure> {
        // Any field, before the relay wait; the form keeps what was typed.
        if SecretKeyLeak.containsSecretKey(edited.values.joined(separator: "\n")) {
            return .failure(SaveFailure(message: SecretKeyLeak.blockMessage))
        }
        // The profile being edited, never whichever account is active now:
        // the active one can change while this waits on the relays.
        let pubkey = existing.pubkey
        let wrongAccount = SaveFailure(message: "The active account changed since Edit Profile opened. Nothing was published; open Edit Profile again from this account.")
        guard ProfileSaveGuard.maySign(profilePubkey: pubkey, formLoadedFor: formLoadedFor,
                                       activePubkey: nostrService.activeHexPubkey) else {
            return .failure(wrongAccount)
        }
        // A kind 0 replaces the whole profile. Start from the newest one on
        // the relays so lud06 and every key this form doesn't show
        // survive; if it can't be fetched, publishing would wipe them, so
        // don't (same rule as the follow list).
        let alsoAsk = RelayConfiguration.profileLookupRelays(
            ownerRelays: (nostrService.outboxRelays[pubkey] ?? []) + (nostrService.relayLists[pubkey] ?? []))
        let lookup = await nostrService.lookupNewestReplaceable(kind: 0, for: pubkey, alsoAsk: alsoAsk)
        guard lookup.event != nil || lookup.confirmedNone else {
            return .failure(SaveFailure(message: "Couldn't load your current profile from the relays. Nothing was changed; try again."))
        }
        let rawMerged = ProfileMetadataMerge.merge(base: ProfileMetadataMerge.parseContent(lookup.event?.content),
                                                initial: initial, edited: edited)
        // A key in a field the form doesn't show is left out, and the person
        // told which field; never the key itself (ProfileSecretKeyStrip).
        let stripped = ProfileSecretKeyStrip.strip(rawMerged, tags: lookup.event?.tags ?? [])
        let merged = stripped.fields
        let baseTags = stripped.tags
        guard let jsonStr = ProfileMetadataMerge.encode(merged) else {
            return .failure(SaveFailure(message: "Could not encode profile."))
        }

        // Checked again after the relay wait, right before signing.
        guard ProfileSaveGuard.maySign(profilePubkey: pubkey, formLoadedFor: formLoadedFor,
                                       activePubkey: nostrService.activeHexPubkey) else {
            return .failure(wrongAccount)
        }
        // The tags go too: NIP-39 `i` identities and NIP-30 emoji set in
        // other clients would be dropped by an empty list.
        // Cancel was tapped during the relay wait or the signature.
        let cancelled = SaveFailure(message: "Cancelled. Nothing was published.")
        guard !Task.isCancelled else { return .failure(cancelled) }
        guard let signed = await nostrService.signEventAsync(kind: 0, content: jsonStr, tags: baseTags) else {
            return .failure(SaveFailure(message: "Could not sign event. Check that your key is available."))
        }
        guard !Task.isCancelled else { return .failure(cancelled) }
        // Whatever signed it, a kind 0 from any key but this profile's own
        // would replace that other account's profile.
        guard ProfileSaveGuard.mayPublish(kind: signed.kind, signedPubkey: signed.pubkey,
                                          profilePubkey: pubkey, formLoadedFor: formLoadedFor) else {
            RelayProcessManager.shared.addLog("Edit Profile: kind 0 signed as \(signed.pubkey.prefix(8))…, editing \(pubkey.prefix(8))… — not published", level: "ERROR")
            return .failure(wrongAccount)
        }

        nostrService.postEvent(signed, onBroadcastOutcome: { outcome in
            guard outcome == .refused else { return }
            Task { @MainActor in onRefused?() }
        }, reach: ProfileReachFeedback.tracker())

        if let removed = stripped.message {
            Task { @MainActor in ErrorNotificationManager.shared.show(removed, style: .warning) }
        }
        var updated = profile(existing, from: merged)
        updated.lud06 = merged["lud06"] as? String
        updated.metadataCreatedAt = signed.created_at
        return .success(updated)
    }

    private static func profile(_ existing: FeedProfile, from merged: [String: Any]) -> FeedProfile {
        var updated = existing
        updated.name = merged[ProfileMetadataMerge.name] as? String
        updated.displayName = merged[ProfileMetadataMerge.displayName] as? String
        updated.about = merged[ProfileMetadataMerge.about] as? String
        updated.pictureURL = (merged[ProfileMetadataMerge.picture] as? String).flatMap { URL(string: $0) }
        updated.bannerURL = (merged[ProfileMetadataMerge.banner] as? String).flatMap { URL(string: $0) }
        updated.nip05 = merged[ProfileMetadataMerge.nip05] as? String
        updated.lud16 = merged[ProfileMetadataMerge.lud16] as? String
        updated.website = merged[ProfileMetadataMerge.website] as? String
        return updated
    }

    // MARK: - Photo upload

    #if os(iOS)
    /// Picture and banner from Photos, uploaded to your Blossom servers; the
    /// URL lands in the field below, the same as pasting one.
    private var photoPickers: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                photoPicker("Picture", selection: $pickedPicture, target: .picture)
                photoPicker("Banner", selection: $pickedBanner, target: .banner)
            }
            if let uploadError {
                Text(uploadError)
                    .font(.appSystem(size: 11))
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func photoPicker(_ title: String, selection: Binding<PhotosPickerItem?>, target: UploadTarget) -> some View {
        let label = photoPickerLabel(title, busy: uploading == target)
        return PhotosPicker(selection: selection, matching: .images) { label }
            .buttonStyle(.plain)
            .disabled(uploading != nil)
            .accessibilityLabel("Choose \(title.lowercased()) from Photos")
    }

    private func photoPickerLabel(_ title: String, busy: Bool) -> some View {
        HStack(spacing: 6) {
            if busy {
                ProgressView().scaleEffect(0.7).tint(.havenPurple)
            } else {
                Image(systemName: "photo.badge.plus")
                    .font(.appSystem(size: 12, weight: .semibold))
            }
            Text(busy ? "Uploading…" : "Choose \(title.lowercased())")
                .font(.appSystem(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(.accentText)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(Color.havenPurple.opacity(0.12))
        .cornerRadius(6)
    }

    private func upload(_ item: PhotosPickerItem?, to target: UploadTarget) {
        guard let item else { return }
        uploading = target
        uploadError = nil
        Task {
            defer {
                uploading = nil
                pickedPicture = nil
                pickedBanner = nil
            }
            do {
                guard let raw = try await item.loadTransferable(type: Data.self),
                      let photo = target == .picture
                          ? ProfilePicture.keptAsPicked(raw) ?? ProfileEditView.jpeg(raw, longEdge: 1024)
                          : ProfileEditView.jpeg(raw, longEdge: 2400) else {
                    uploadError = "Couldn't read that photo."
                    return
                }
                let blob = try await ModePostPublisher.upload(data: photo, mimeType: ProfilePicture.mimeType(of: photo),
                                                              configService: configService, nostrService: nostrService)
                switch target {
                case .picture: pictureURL = blob.url.absoluteString
                case .banner: bannerURL = blob.url.absoluteString
                }
            } catch {
                uploadError = error.localizedDescription
            }
        }
    }

    /// A JPEG no longer than `longEdge` on its long side. Photos hands over
    /// HEIC at full camera size; a profile picture is shown at 72 points.
    private static func jpeg(_ data: Data, longEdge: CGFloat) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let scale = min(1, longEdge / max(size.width, size.height, 1))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.88)
    }
    #endif

    /// Cancel or a swipe down: closes an untouched form, asks about any other.
    private func leave() {
        goAfterDiscard = nil
        if hasChanges || uploading != nil { confirmingDiscard = true } else { close() }
    }

    /// Closes without saving, stopping a save under way.
    private func close() {
        saveTask?.cancel()
        performDismiss()
    }

    private func performDismiss() {
        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}

private struct KeyboardModifier: ViewModifier {
    let kind: ProfileEditView.KeyboardKind

    func body(content: Content) -> some View {
        #if os(iOS)
        switch kind {
        case .urlLike:
            content
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled(true)
        case .emailLike:
            content
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                .autocorrectionDisabled(true)
        case .default:
            content
        }
        #else
        content
        #endif
    }
}
