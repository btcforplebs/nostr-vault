import SwiftUI

/// Following or Discover with no posts and nothing loading (FeedRetryRule):
/// tries again by itself a few times, and always offers "Try again".
struct FeedRetryView: View {
    @ObservedObject var feedService: FeedService
    @ObservedObject private var retries = FeedAutoRetry.shared

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.appSystem(size: 44, weight: .thin))
                .foregroundColor(.accentText)
            Text(FeedRetryRule.title)
                .font(.appSystem(size: 20, weight: .bold))
            HStack(spacing: 8) {
                if retries.autoRetrying { ProgressView().controlSize(.small) }
                Text(retries.autoRetrying ? FeedRetryRule.retryingText : FeedRetryRule.stoppedText)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button {
                retries.tryNow(feedService)
            } label: {
                Label(FeedRetryRule.tryAgain, systemImage: "arrow.clockwise")
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(.onAccent)
                    .frame(maxWidth: 280)
                    .padding(.vertical, 12)
                    .background(Color.havenPurple)
                    .cornerRadius(10)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("feed.tryAgain")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.platformControlBackground)
        .onAppear { retries.scheduleNext(feedService) }
    }
}

/// The automatic tries for the feed on screen. Kept outside the view: each
/// try shows loading rows, which replaces the retry view, and the count must
/// survive that. It starts over when posts arrive, the feed changes, or the
/// account switches.
@MainActor
final class FeedAutoRetry: ObservableObject {
    static let shared = FeedAutoRetry()

    @Published private(set) var autoRetrying = true
    private var done = 0
    private var scope = ""
    private var pending: Task<Void, Never>?

    private init() {}

    private func currentScope(_ feed: FeedService) -> String {
        "\(ConfigService.shared.activeAccountHexPubkey)|\(feed.feedMode.rawValue)"
    }

    /// Called each time the retry screen shows: schedules the next automatic
    /// try, or stops once `FeedRetryRule.autoTries` have run.
    func scheduleNext(_ feed: FeedService) {
        let now = currentScope(feed)
        if now != scope { scope = now; done = 0 }
        pending?.cancel()
        guard FeedRetryRule.triesAgain(done: done) else { autoRetrying = false; return }
        autoRetrying = true
        let attempt = done + 1
        pending = Task { @MainActor [weak self, weak feed] in
            try? await Task.sleep(nanoseconds: UInt64(FeedRetryRule.delay(attempt: attempt) * 1_000_000_000))
            guard !Task.isCancelled, let self, let feed, self.currentScope(feed) == now,
                  feed.filteredNotes.isEmpty else { return }
            // A load already under way counts as this try.
            if !feed.isLoadingFeed { feed.refresh() }
            self.done = attempt
            // If the refresh didn't take the screen away (contacts still
            // loading, paused), the next try still comes.
            self.scheduleNext(feed)
        }
    }

    /// "Try again": now, and the automatic tries start over.
    func tryNow(_ feed: FeedService) {
        pending?.cancel()
        done = 0
        autoRetrying = true
        feed.refresh()
    }
}
