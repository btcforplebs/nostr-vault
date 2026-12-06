import SwiftUI

/// Who reacted to a message (DM or group): opened by tapping its reaction
/// chips (Logen 2026-12-06), one section per emoji with each person's
/// picture and name, as in iMessage's tapback details. You are listed as "You".
/// Android twin: none yet.
struct MessageReactorsSheet: View {
    let chips: [ReactionGrouping.Group]
    let me: String
    @ObservedObject var nostrService: NostrService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(chips, id: \.key) { chip in
                    Section {
                        ForEach(chip.reactorPubkeys, id: \.self) { pubkey in
                            row(pubkey, chip: chip)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            ReactionGlyph(chip.emoji, custom: chip.custom, fontSize: 15)
                            Text("\(chip.count)")
                        }
                    }
                }
            }
            .navigationTitle("Reactions")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { nostrService.fetchMissingProfiles(for: chips.flatMap(\.reactorPubkeys)) }
    }

    private func row(_ pubkey: String, chip: ReactionGrouping.Group) -> some View {
        let profile = nostrService.profiles[pubkey]
        let isMe = pubkey.lowercased() == me.lowercased()
        let name = isMe ? "You" : CleanMode.shown(profile?.bestName ?? String(pubkey.prefix(8)) + "…")
        return HStack(spacing: 10) {
            AvatarView(url: profile?.pictureURL, pubkey: pubkey, size: 32).clipShape(Circle())
            Text(name)
                .font(.appSystem(size: 15, weight: isMe ? .semibold : .regular))
                .lineLimit(1)
            Spacer()
            ReactionGlyph(chip.emoji, custom: chip.custom, fontSize: 17)
        }
        .accessibilityElement(children: .combine)
    }
}
