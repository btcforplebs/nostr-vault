import Foundation
import Combine

/// Both sides of the Dashboard's zaps pill, loaded beside the dashboard's
/// other cards (`FeedDashboardStore.refresh`). Reading and showing only.
///
/// "Sats you zapped" starts from the on-device log, which always answers,
/// then the public receipts and the wallet's history are joined in by payment
/// hash as each arrives. The card never waits for the wallet: a sleeping one
/// can take 15 s.
@MainActor
final class DashboardZapsStore: ObservableObject {
    static let shared = DashboardZapsStore()

    @Published private(set) var received: DashboardZapSide = .loading
    @Published private(set) var sent: DashboardZapSide = .loading

    private var generation = 0
    private var account = ""
    /// What the relays and the wallet last said for `account`, nil until they
    /// answer; kept between loads of one account so a refresh does not blink.
    private var receipts: [DashboardZap]?
    private var wallet: [DashboardZap]?
    /// Sources still on their way for `generation`.
    private var waiting = 0

    private static let walletPage = 50, walletPages = 4

    private init() {}

    func refresh(owner: String) {
        generation += 1
        let gen = generation
        guard !owner.isEmpty else {
            (received, sent, account) = (.loading, .loading, "")
            return
        }
        // Another account's numbers never show while this one's load.
        if account != owner {
            (received, sent) = (.loading, .loading)
            (receipts, wallet) = (nil, nil)
        }
        account = owner

        let since = Int(Date().timeIntervalSince1970 - DashboardZaps.window)
        let config = ConfigService.shared.config
        let receivedRelays = DashboardZapsCounter.receivedRelays(vault: config.nostrURL, readRelays: config.readRelays)
        let sentRelays = DashboardZapsCounter.sentRelays(vault: config.nostrURL, readRelays: config.readRelays,
                                                         published: NostrService.shared.relayLists[owner] ?? [])
        let log = SentZapLog.load(account: owner)
        let asksWallet = !config.nwcURI.isEmpty
        if !asksWallet { wallet = nil }
        waiting = asksWallet ? 2 : 1
        showSent(log, since)

        Task {
            let side = await DashboardZapsCounter.received(me: owner, relays: receivedRelays, since: since, using: .live)
            guard gen == self.generation else { return }
            self.received = side
            NostrService.shared.fetchMissingProfiles(for: side.zaps.compactMap(\.person))
        }
        Task {
            let found = await DashboardZapsCounter.sentReceipts(me: owner, relays: sentRelays, since: since, using: .live)
            guard gen == self.generation else { return }
            if let found { self.receipts = found }
            self.waiting -= 1
            self.showSent(log, since)
            NostrService.shared.fetchMissingProfiles(for: (found ?? []).compactMap(\.person))
        }
        guard asksWallet else { return }
        Task {
            // Never waited for: a sleeping wallet can take 15 s.
            var rows: [WalletTransaction] = []
            var answered = false
            for page in 0..<Self.walletPages {
                guard let txs = try? await NWCService.listTransactions(limit: Self.walletPage, offset: page * Self.walletPage) else { break }
                answered = true
                rows += txs
                if txs.count < Self.walletPage || txs.allSatisfy({ Int($0.createdAt.timeIntervalSince1970) < since }) { break }
            }
            guard gen == self.generation else { return }
            if answered {
                self.wallet = DashboardZaps.sent(wallet: rows, me: owner, since: since,
                                                 isSignedRequest: { NostrEventVerifier.isValid(json: $0) })
            }
            self.waiting -= 1
            self.showSent(log, since)
        }
    }

    /// A zap paid since the last load shows without asking anyone again.
    func rereadLog(owner: String) {
        guard owner == account, case .known = sent else { return }
        showSent(SentZapLog.load(account: owner), Int(Date().timeIntervalSince1970 - DashboardZaps.window))
    }

    /// The log's zaps show at once; "Couldn't check" only once every source is done.
    private func showSent(_ log: [SentZap], _ since: Int) {
        let side = DashboardZaps.sentSide(log: log, wallet: wallet, receipts: receipts, since: since)
        if side == .couldntCheck, waiting > 0 { sent = .loading } else { sent = side }
    }
}

extension DashboardZapsCounter.Checks {
    static let live = DashboardZapsCounter.Checks(
        query: { filters, relays, onAnswered in
            await ZapHistoryService.query(filters: filters, relays: relays, timeout: 8, onAnswered: onAnswered)
        },
        isSigned: { NostrEventVerifier.isValid($0) },
        isSignedRequest: { NostrEventVerifier.isValid(json: $0) },
        publisher: { await ZapValidationService.authorizedPublisher(for: $0) },
        hasZapAddress: {
            let profile = NostrService.shared.profiles[$0]
            return ZapAddress.of(lud16: profile?.lud16, lud06: profile?.lud06) != nil
        })
}
