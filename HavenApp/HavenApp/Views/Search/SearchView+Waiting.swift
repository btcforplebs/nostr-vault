import SwiftUI

extension SearchView {
    /// Nothing to show yet, with sources still out.
    @ViewBuilder
    var waitingState: some View {
        if pendingDirectNoteId != nil {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(Color.havenPurple)
                Text("Looking up note...")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SearchWaitingView(query: searchQuery) { vaultHint }
        }
    }

    /// "3 in your Vault": the account in use wrote notes that match, which
    /// this page leaves out. A tap searches the Vault for the same words.
    @ViewBuilder
    var vaultHint: some View {
        let count = globalSnapshot?.vaultNoteIds.count ?? 0
        if count > 0 {
            Button {
                VaultSearchRequest.open(query: searchQuery)
            } label: {
                HStack(spacing: 6) {
                    Text("\(count.formatted()) in your Vault")
                    Image(systemName: "chevron.right")
                        .font(.appSystem(size: 11, weight: .semibold))
                }
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.accentText)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Searches your Vault for the same words")
        }
    }
}

/// The spinner, and after two seconds without a hit "Nothing found so far"
/// while the slower servers finish. The two seconds start over on each key.
struct SearchWaitingView<Hint: View>: View {
    static var quietFor: Duration { .seconds(2) }

    let query: String
    @ViewBuilder let hint: Hint
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
                .tint(Color.havenPurple)
            if isSlow {
                Text("Nothing found so far")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                Text("Slower servers are still looking.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                hint
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: query) {
            isSlow = false
            try? await Task.sleep(for: Self.quietFor)
            if !Task.isCancelled { isSlow = true }
        }
    }
}
