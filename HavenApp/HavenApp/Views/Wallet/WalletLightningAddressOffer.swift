import SwiftUI

/// M10 (Logen 2026-12-13): the linked wallet card offers the link's own
/// lightning address (`lud16=`, Zeus adds it by default) as the profile's.
/// Only Use it publishes: a kind 0 built by Edit Profile's own save (newest
/// profile from the relays, only `lud16` changed, account checks). Not now
/// hides it for this account and address.
struct WalletLightningAddressOffer: View {
    @EnvironmentObject var nostrService: NostrService
    let uri: String

    @State private var dismissed = WalletLightningAddress.dismissed()
    @State private var saving = false
    @State private var saved: String?
    @State private var error: String?
    /// The account `saved` and `error` are about; another one sees neither.
    @State private var outcomeFor = ""

    private var account: String { nostrService.activeHexPubkey }
    private var current: String? { nostrService.profiles[account]?.lud16 }

    private var address: String? {
        guard !account.isEmpty, ConfigService.shared.activeAccountCanSign else { return nil }
        return WalletLightningAddress.offer(uri: uri, profileLud16: current,
                                            dismissed: dismissed, account: account)
    }

    var body: some View {
        if let saved, outcomeFor == account {
            Label("\(saved) is your lightning address now.", systemImage: "checkmark.circle.fill")
                .font(.appSystem(size: 13, weight: .medium))
                .foregroundColor(.green)
                .fixedSize(horizontal: false, vertical: true)
        } else if let address {
            offer(address)
        }
    }

    private func offer(_ address: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Receive zaps in this wallet?", systemImage: "bolt.badge.checkmark")
                .font(.appSystem(size: 14, weight: .semibold))
                .foregroundColor(.primary)
            Text(message(address))
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button { use(address) } label: {
                    HStack(spacing: 6) {
                        if saving { ProgressView().controlSize(.small) }
                        Text(saving ? "Saving…" : "Use it")
                            .font(.appSystem(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .tint(.havenPurple)
                .accessibilityHint("Puts \(address) on your profile")
                Button {
                    WalletLightningAddress.dismiss(account: account, address: address)
                    dismissed = WalletLightningAddress.dismissed()
                } label: {
                    Text("Not now")
                        .font(.appSystem(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.bordered)
            }
            .disabled(saving)
            if let error, outcomeFor == account {
                Text(error)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.havenZapGold.opacity(0.10)))
        .accessibilityElement(children: .contain)
    }

    private func message(_ address: String) -> String {
        var text = "Your wallet link came with the lightning address \(address). Put it on your profile so zaps to you land in this wallet."
        if let old = current?.trimmingCharacters(in: .whitespacesAndNewlines), !old.isEmpty {
            text += " It replaces \(old)."
        }
        return text + " Nothing changes until you tap Use it."
    }

    private func use(_ address: String) {
        let pubkey = account
        let shownBefore = nostrService.profiles[pubkey]
        let existing = shownBefore ?? FeedProfile(pubkey: pubkey)
        let initial = [ProfileMetadataMerge.lud16: existing.lud16 ?? ""]
        let edited = [ProfileMetadataMerge.lud16: address]
        saving = true
        saved = nil
        error = nil
        outcomeFor = pubkey
        Task {
            let result = await ProfileEditView.publish(
                nostrService: nostrService, existing: existing, formLoadedFor: pubkey,
                initial: initial, edited: edited,
                onRefused: {
                    nostrService.profiles[pubkey] = shownBefore
                    guard outcomeFor == pubkey else { return }
                    saved = nil
                    error = "Not saved: no relay accepted the profile change. Try again."
                })
            switch result {
            case .success(let updated):
                nostrService.profiles[pubkey] = updated
                nostrService.saveProfilesThrottled()
                saved = address
            case .failure(let failure):
                error = failure.message
            }
            saving = false
        }
    }
}
