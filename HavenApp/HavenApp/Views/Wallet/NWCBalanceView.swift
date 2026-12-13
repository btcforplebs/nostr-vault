import SwiftUI

/// The NWC balance as both wallet pages show it: "Spendable", the number,
/// what the wallet app's number means (Zeus: budget left), and on a failed read the last balance with its
/// age and what to do (WalletAppRules).
struct NWCBalanceView: View {
    @ObservedObject private var store = NWCBalanceStore.shared
    let uri: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Spendable")
                .font(.appSystem(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(store.sats.map { $0.formatted() } ?? "--")
                    .font(.appSystem(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(store.sats == nil || store.error != nil ? .secondary : .primary)
                Text("sats")
                    .font(.appSystem(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
                if store.error != nil, store.sats != nil, let at = store.fetchedAt {
                    Text(WalletAppRules.balanceAge(since: at))
                        .font(.appSystem(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if let note = WalletAppRules.spendableNote(WalletAppTag.app(for: uri)) {
                Text(note)
                    .font(.appSystem(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.error {
                Text(error)
                    .font(.appCaption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { store.show(uri: uri) }
    }
}
