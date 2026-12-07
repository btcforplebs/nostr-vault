import SwiftUI

/// The Song form's "Split zaps" part: people who share this song's zaps
/// (NIP-57 `zap` tags), each with a weight. Empty = you get every zap, as
/// before. Adding the first person adds you too, at weight 1, so you keep a
/// share unless you remove yourself.
struct SongSplitEditor: View {
    @Binding var recipients: [SongZapSplit.Recipient]
    /// The publishing account (hex).
    let owner: String
    @ObservedObject private var nostr = NostrService.shared
    @State private var entry = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Split zaps").font(.appSystem(size: 15, weight: .semibold))
            Text(recipients.isEmpty
                 ? "Zaps for this song go to you. Add people to share them."
                 : "Each zap is shared by weight.")
                .font(.appSystem(size: 12)).foregroundColor(.secondary)
            ForEach($recipients, id: \.pubkey) { $person in
                row($person)
            }
            HStack {
                TextField("npub of someone to add", text: $entry)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(add)
                Button("Add", action: add).disabled(entry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let problem {
                Text(problem).font(.appSystem(size: 12)).foregroundColor(.secondary)
            }
        }
    }

    private func row(_ person: Binding<SongZapSplit.Recipient>) -> some View {
        let pubkey = person.wrappedValue.pubkey
        let name = pubkey == owner ? "You" : (nostr.profiles[pubkey]?.bestName ?? String(pubkey.prefix(8)))
        let percent = SongZapSplit.percent(person.wrappedValue, of: recipients)
        return HStack(spacing: 8) {
            AvatarView(url: nostr.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 28)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(percent)%").monospacedDigit().foregroundColor(.secondary)
            Stepper("Weight \(person.wrappedValue.weight)", value: person.weight, in: 1...100)
                .labelsHidden()
                .accessibilityLabel("Weight for \(name)")
                .accessibilityValue("\(person.wrappedValue.weight), \(percent) percent")
            Text("\(person.wrappedValue.weight)").monospacedDigit().frame(minWidth: 24)
            Button { recipients.removeAll { $0.pubkey == pubkey } } label: {
                Image(systemName: "minus.circle.fill").foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
        }
        .font(.appSystem(size: 14))
    }

    private func add() {
        problem = nil
        guard let hex = SongSplitEditor.hex(from: entry) else {
            problem = "That isn't an npub."
            return
        }
        guard !recipients.contains(where: { $0.pubkey == hex }) else {
            problem = "Already in the split."
            entry = ""
            return
        }
        if recipients.isEmpty, hex != owner, !owner.isEmpty {
            recipients.append(.init(pubkey: owner, relay: nil, weight: 1))
        }
        recipients.append(.init(pubkey: hex, relay: nil, weight: 1))
        entry = ""
        if nostr.profiles[hex] == nil { nostr.fetchMissingProfiles(for: [hex]) }
    }

    /// An npub (with or without `nostr:`) or 64-hex, as lowercased hex.
    static func hex(from raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("nostr:") { text = String(text.dropFirst(6)) }
        if text.count == 64, text.allSatisfy(\.isHexDigit) { return text.lowercased() }
        guard let decoded = Bech32.decode(text), decoded.hrp == "npub" else { return nil }
        let hex = decoded.hexString.lowercased()
        return hex.count == 64 ? hex : nil
    }
}
