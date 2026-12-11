import SwiftUI

/// Set up the built-in wallet (A3; RESEARCH/NV_WALLET_MINT_ONBOARDING_2026_12_11.md
/// Option B). The mints with how many people you follow recommend each, a
/// "Suggested" badge on the vetted few, NOTHING ticked until the user ticks
/// it, a Paste-a-mint-URL row read through NUT-06, and Create wallet only
/// once at least one mint is ticked. Create goes through the new-wallet gate
/// (`CashuWalletSetup`). Android twin: `ui/screens/wallet/WalletCashuSetup.kt` (D3).
struct WalletCashuSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recs = MintRecommendationLoader()
    @StateObject private var setup = CashuWalletSetup()
    @State private var chosen: Set<String> = []
    @State private var pasted = ""
    @State private var checking = false
    @State private var pasteLine: String?
    @State private var othersCleared = false

    /// On a Mac: the other own devices that push into this Vault (G2).
    private let others = CashuVaultSyncer.pushInDevices()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                mintList
                pasteRow
                if !others.isEmpty { othersBlock }
                createBlock
            }
            .padding(16)
        }
        .navigationTitle("Built-in wallet")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await recs.load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Set up your built-in wallet")
                .font(.appSystem(size: 20, weight: .bold))
            Text("A mint holds your sats. Pick one or two you trust. You can add or move mints later.")
                .font(.appSystem(size: 14))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .settingInfo(.walletMints)
        }
    }

    private var mintList: some View {
        VStack(spacing: 0) {
            ForEach(recs.rows) { row in
                MintChoiceRow(row: row, ticked: chosen.contains(row.url)) {
                    if chosen.contains(row.url) { chosen.remove(row.url) } else { chosen.insert(row.url) }
                }
                .disabled(setup.stage.busy)
                if row.id != recs.rows.last?.id { Divider().padding(.leading, 44) }
            }
            if recs.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for mints people you follow recommend…")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
                .padding(12)
            }
        }
        .walletCardInset()
    }

    private var pasteRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Paste a mint URL", text: $pasted)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit { Task { await check() } }
                Button {
                    Task { await check() }
                } label: {
                    if checking { ProgressView().controlSize(.small) } else { Text("Check") }
                }
                .buttonStyle(.bordered)
                .disabled(checking || pasted.trimmingCharacters(in: .whitespaces).isEmpty || setup.stage.busy)
            }
            if let pasteLine {
                Text(pasteLine)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
        }
    }

    #if os(macOS)
    private static let othersIntro = "Your other devices copy into this Mac:"
    #else
    private static let othersIntro = "Your other phones and iPads:"
    #endif

    /// G2/G3: this device can't tell whether another of yours holds a
    /// wallet its Vault hasn't got yet. Opening the app there isn't enough:
    /// a catch-up only runs when one is due (Tron M1), so Sync now it is.
    private var othersBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Self.othersIntro) \(others.map(\.displayName).joined(separator: ", ")). If one of them already has a built-in wallet, open Nostr Vault there and tap Sync now (Settings › Your Devices) first, so this device picks that wallet up instead of making a second one.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("None of my other devices has a built-in wallet", isOn: $othersCleared)
                .font(.appSystem(size: 14))
                .disabled(setup.stage.busy)
        }
        .padding(12)
        .walletCardInset()
    }

    private var canCreate: Bool {
        MintRecommendations.canCreate(chosen: chosen) && (others.isEmpty || othersCleared) && !setup.stage.busy
    }

    @ViewBuilder
    private var createBlock: some View {
        switch setup.stage {
        case .created(let mints):
            done("Your built-in wallet is ready, with \(mints.count == 1 ? "1 mint" : "\(mints.count) mints").")
        case .foundExisting:
            done("Your built-in wallet was already on your Vault. It's back on this device.")
        default:
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    let mints = recs.rows.map(\.url).filter { chosen.contains($0) }
                    Task { await setup.create(mints: mints, othersCleared: othersCleared) }
                } label: {
                    Text("Create wallet")
                        .font(.appSystem(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(!canCreate)
                if let line = stageLine {
                    HStack(alignment: .top, spacing: 8) {
                        if setup.stage.busy { ProgressView().controlSize(.small) }
                        Text(line)
                            .font(.appCaption)
                            .foregroundColor(setup.stage.isStopped ? .orange : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func done(_ line: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(line, systemImage: "checkmark.circle.fill")
                .font(.appSystem(size: 14, weight: .medium))
                .foregroundColor(.green)
            Button("Done") { dismiss() }
                .buttonStyle(.bordered)
        }
    }

    private var stageLine: String? {
        switch setup.stage {
        case .idle:
            return chosen.isEmpty ? "Pick at least one mint to create your wallet." : nil
        case .catchingUp(let names):
            return "Checking in with \(names.joined(separator: ", ")) so we don't make a second wallet…"
        case .reading: return "Looking for a wallet on your Vault…"
        case .creating: return "Making your wallet…"
        case .stopped(let why): return why
        case .created, .foundExisting: return nil
        }
    }

    private func check() async {
        let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !checking else { return }
        checking = true
        defer { checking = false }
        pasteLine = nil
        switch await CashuMintProbe.check(text) {
        case .failure(let why):
            pasteLine = CashuMintProbe.line(why)
        case .success(let info):
            guard info.takesSats else {
                pasteLine = "This mint doesn't take sats."
                return
            }
            recs.add(info)
            chosen.insert(info.url) // the user's own pick
            pasteLine = info.name
            pasted = ""
        }
    }
}

/// One mint in the set-up list: tick, name, URL, trust line, Suggested badge.
private struct MintChoiceRow: View {
    let row: MintRecommendations.Row
    let ticked: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                    .font(.appSystem(size: 20))
                    .foregroundColor(ticked ? .green : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(row.name)
                            .font(.appSystem(size: 15, weight: .semibold))
                            .foregroundColor(.primary)
                        if row.suggested {
                            Text("Suggested")
                                .font(.appSystem(size: 11, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.18))
                                .foregroundColor(.green)
                                .cornerRadius(5)
                        }
                    }
                    Text(MintRecommendations.displayHost(row.url))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let trust = row.trustLine {
                        Label(trust, systemImage: "person.2.fill")
                            .font(.appSystem(size: 12))
                            .foregroundColor(.accentText)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(ticked ? [.isSelected] : [])
    }
}

private extension CashuWalletSetup.Stage {
    var isStopped: Bool { if case .stopped = self { return true } else { return false } }
}

private extension View {
    /// The card look without the screen-edge padding `walletCard` adds.
    func walletCardInset() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.platformControlBackground.opacity(0.6))
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.platformSeparator.opacity(0.4), lineWidth: 1))
    }
}
