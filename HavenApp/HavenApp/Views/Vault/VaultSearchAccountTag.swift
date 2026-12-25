import SwiftUI

/// Whose a Vault search result is: the account that wrote, reposted, liked or
/// bookmarked it, by picture and name. Several are listed together.
struct VaultSearchAccountTag: View {
    /// Lowercased hex, in switcher order.
    let accounts: [String]
    @EnvironmentObject var nostrService: NostrService

    private static let pictures = 3

    var body: some View {
        if !accounts.isEmpty {
            HStack(spacing: 6) {
                HStack(spacing: -6) {
                    ForEach(accounts.prefix(Self.pictures), id: \.self) { hex in
                        AvatarView(url: nostrService.profiles[hex]?.pictureURL, pubkey: hex, size: 18)
                    }
                }
                Text(names)
                    .font(.appSystem(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("From \(names)")
        }
    }

    private var names: String {
        accounts.map { nostrService.profiles[$0]?.bestName ?? "npub…" + String($0.suffix(6)) }
            .joined(separator: ", ")
    }
}
