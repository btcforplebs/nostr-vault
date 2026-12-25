import SwiftUI

/// Logen (2026-12-14, 8064d0c2): the profile's lightning address (`lud16`)
/// lives with the wallet, behind the top-left lightning button, not in Edit
/// Profile. Save publishes a kind 0 through Edit Profile's own save
/// (`ProfileEditView.publish`: newest profile from the relays, only `lud16`
/// changed, account checks), the same path the wallet card's Use it takes.
/// Android twin: `ui/screens/wallet/WalletLightningAddressCard.kt`.
struct WalletLightningAddressCard: View {
    @EnvironmentObject var nostrService: NostrService

    @State private var text = ""
    @State private var shown: String?
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?

    private var account: String { nostrService.activeHexPubkey }
    private var current: String { nostrService.profiles[account]?.lud16 ?? "" }
    private var canSign: Bool { !account.isEmpty && ConfigService.shared.activeAccountCanSign }

    var body: some View {
        if canSign {
            card
                .onAppear { load() }
                // The cached profile can hold an older lud16 than the relays:
                // the newest kind 0 lands through onChange(of: current).
                .task(id: account) { _ = await nostrService.refreshNewestProfile(account) }
                // A save elsewhere (the wallet card's Use it, a fresh profile
                // from the relays) shows here unless something is typed.
                .onChange(of: current) { _, new in
                    if !saving, text == (shown ?? "") { text = new; shown = new }
                }
                .onChange(of: account) { _, _ in load() }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            WalletCardHeader(title: "LIGHTNING ADDRESS", systemImage: "bolt.circle.fill", tint: .havenZapGold)
            Text("Zaps to you go to this address. It's on your profile.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("you@walletofsatoshi.com", text: $text)
                .font(.appSystem(size: 14, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
                .disabled(saving)
                .onSubmit { if canSave { save() } }
                .accessibilityLabel("Lightning address")
            if let problem = WalletLightningAddress.typedProblem(text) {
                Text(problem)
                    .font(.appCaption)
                    .foregroundColor(.orange)
            }
            if changed {
                Button { save() } label: {
                    HStack(spacing: 6) {
                        if saving { ProgressView().controlSize(.small) }
                        Text(saving ? "Saving…" : "Save")
                            .font(.appSystem(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                .disabled(!canSave)
            } else if saved {
                Label("Saved to your profile.", systemImage: "checkmark.circle.fill")
                    .font(.appSystem(size: 13, weight: .medium))
                    .foregroundColor(.green)
            }
            if let error {
                Text(error)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .walletCard()
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changed: Bool { trimmed != (shown ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { changed && !saving && WalletLightningAddress.typedProblem(text) == nil }

    private func load() {
        text = current
        shown = current
        saved = false
        error = nil
    }

    private func save() {
        let pubkey = account
        let shownBefore = nostrService.profiles[pubkey]
        let existing = shownBefore ?? FeedProfile(pubkey: pubkey)
        let initial = [ProfileMetadataMerge.lud16: shown ?? ""]
        let edited = [ProfileMetadataMerge.lud16: trimmed]
        saving = true
        saved = false
        error = nil
        Task {
            let result = await ProfileEditView.publish(
                nostrService: nostrService, existing: existing, formLoadedFor: pubkey,
                initial: initial, edited: edited,
                onRefused: {
                    nostrService.profiles[pubkey] = shownBefore
                    guard account == pubkey else { return }
                    // Before the old address comes back: what was typed no
                    // longer matches the profile, so it stays, with Save.
                    shown = shownBefore?.lud16 ?? ""
                    saved = false
                    error = "Not saved: no relay accepted the profile change. Try again."
                })
            switch result {
            case .success(let updated):
                nostrService.profiles[pubkey] = updated
                nostrService.saveProfilesThrottled()
                if account == pubkey {
                    shown = updated.lud16 ?? ""
                    text = shown ?? ""
                    saved = true
                }
            case .failure(let failure):
                if account == pubkey { error = failure.message }
            }
            saving = false
        }
    }
}
