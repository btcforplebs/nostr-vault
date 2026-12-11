import Foundation
import Combine

/// When the built-in wallet talks to the Vault (A2): once per launch per
/// account, when the Vault relay is running and the account is active,
/// restore from the Vault (this is how a device with no wallet.json, such as
/// one restored from a backup, gets the wallet back), then publish anything
/// unsent (a spend the app died after, §4 risk 3) and read the copy back.
/// After every payment from the wallet, publish again.
///
/// One sync at a time per account. An account without a key or signer here,
/// or one the Vault doesn't take private posts from, is left alone. The
/// outcome per account is kept for the wallet screens (A3); they may make a
/// new wallet only when `mayCreateWallet` says so (`CashuNewWalletGate`). A
/// read that found nothing, or couldn't open every event, is read again when
/// a mesh copy finishes or the relay starts, never kept for the launch. Android twin: `service/cashu/CashuVaultSyncer.kt` (D2).
@MainActor
final class CashuVaultSyncer: ObservableObject {
    static let shared = CashuVaultSyncer()

    /// The last restore per account (hex).
    @Published private(set) var outcomes: [String: CashuRestoreOutcome] = [:]
    /// When each account's last restore read the Vault (Unix s).
    private(set) var readAt: [String: Int] = [:]
    /// Where each account's wallet is kept, after the last read-back.
    @Published private(set) var copies: [String: CashuVaultCopies] = [:]
    /// The last publish per account that didn't finish (nil once one does).
    @Published private(set) var publishFailures: [String: String] = [:]

    private var restored: Set<String> = []
    private var running: Set<String> = []
    private var again: Set<String> = []
    /// Retries so far per account after `cantReachVault` (CashuRestoreRetry).
    private var unreachableTries: [String: Int] = [:]
    private var retryScheduled: Set<String> = []
    private var subs = Set<AnyCancellable>()

    private init() {
        RelayProcessManager.shared.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard state == .running else { return }
                // A fresh relay start gets the full retry budget again.
                self?.unreachableTries.removeAll()
                self?.syncActive()
            }
            .store(in: &subs)
        ConfigService.shared.$config
            .map(\.activeAccountNpub)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // Switching back to an account gets the full retry budget again.
                self?.unreachableTries.removeAll()
                self?.syncActive()
            }
            .store(in: &subs)
        // A finished mesh copy may have just brought the wallet into this
        // device's Vault: read again if the last read settled nothing.
        MeshCopyV2Service.shared.$syncState
            .map(\.lastAt)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncActive() }
            .store(in: &subs)
    }

    /// Starts the watchers (called once at launch, on iOS from AppDelegate and
    /// on the Mac from HavenApp). The relay state publisher sends its current
    /// value on subscribe, so a Vault already running syncs at once.
    static func start() { _ = shared }

    /// Restore (first time this launch) and publish for the active account.
    func syncActive() {
        guard RelayProcessManager.shared.state == .running else { return }
        let me = ZapPayer.activeAccountHex()
        guard Self.mayUseVault(me) else { return }
        run(me)
    }

    /// After a payment or any other change to `accountHex`'s wallet.
    func walletChanged(accountHex: String) {
        let me = accountHex.lowercased()
        guard CashuVaultLink.isActive(me), Self.mayUseVault(me) else { return }
        run(me)
    }

    private func run(_ me: String) {
        guard !running.contains(me) else {
            again.insert(me) // one more pass after the one in flight
            return
        }
        running.insert(me)
        Task { @MainActor in
            await self.pass(me)
            self.running.remove(me)
            if self.again.remove(me) != nil { self.run(me) }
        }
    }

    private func pass(_ me: String) async {
        let io = CashuVaultLink.io(accountHex: me)
        if !restored.contains(me) {
            let started = Int(Date().timeIntervalSince1970)
            let outcome = await CashuVaultSync.restore(accountHex: me, io: io)
            outcomes[me] = outcome
            readAt[me] = started
            if !outcome.readAgain { restored.insert(me) }
            retryIfUnreachable(me, outcome)
            // Nothing settled yet: read again on the next relay start, account
            // switch or finished copy. A part-opened restore still publishes.
            guard case .restored = outcome else { return }
        }
        guard CashuWalletService.exists(accountHex: me),
              let wallet = try? CashuWalletService.wallet(accountHex: me) else { return }
        let result = await CashuVaultSync.publish(wallet, io: io)
        publishFailures[me] = result.failure
        let holds = await CashuVaultSync.vaultHoldsWallet(accountHex: me, io: io)
        let desktops = ConfigService.shared.config.meshDevices.filter { $0.role == .mac }.count
        copies[me] = CashuVaultCopies(thisVault: holds, desktopVaults: desktops)
    }

    /// The Vault didn't answer (usually still starting at launch): read again
    /// after a back-off, a few times, while the account stays active.
    private func retryIfUnreachable(_ me: String, _ outcome: CashuRestoreOutcome) {
        guard outcome == .cantReachVault else {
            unreachableTries[me] = nil
            return
        }
        let attempt = (unreachableTries[me] ?? 0) + 1
        guard let wait = CashuRestoreRetry.delay(attempt: attempt),
              retryScheduled.insert(me).inserted else { return }
        unreachableTries[me] = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.retryScheduled.remove(me)
            guard ZapPayer.activeAccountHex() == me, !self.restored.contains(me) else { return }
            self.syncActive()
        }
    }

    /// Whether the wallet screens may make a new wallet for `accountHex`
    /// (CashuNewWalletGate): the user asked at `askedAt`, every paired
    /// desktop Vault caught up well from a run started after that, and the
    /// Vault read after them found nothing. On a Mac with other devices
    /// paired, the user must also have cleared them (`othersCleared`).
    func mayCreateWallet(accountHex: String, askedAt: Int, othersCleared: Bool) -> Bool {
        let me = accountHex.lowercased()
        return CashuNewWalletGate.allows(outcomes[me], readAt: readAt[me], askedAt: askedAt,
                                         desktops: Self.copyInDesktops(),
                                         caughtUp: Self.catchUps(),
                                         phones: Self.pushInDevices().map(\.npub),
                                         phonesCleared: othersCleared)
    }

    /// Each device's last good catch-up, for the gate.
    static func catchUps() -> [String: CashuNewWalletGate.CatchUp] {
        MeshCopyV2Service.shared.syncState.caughtUp.mapValues { .init(from: $0.from, at: $0.at) }
    }

    /// Reads the Vault again now, whatever the last read said, and keeps the
    /// outcome for the gate. Waits for a pass in flight first, so the read
    /// starts after it (and after anything it brought in). A wallet found
    /// here goes on to publish as usual.
    func readNow(accountHex: String) async -> CashuRestoreOutcome {
        let me = accountHex.lowercased()
        while running.contains(me) { try? await Task.sleep(nanoseconds: 200_000_000) }
        running.insert(me)
        let started = Int(Date().timeIntervalSince1970)
        let outcome = await CashuVaultSync.restore(accountHex: me, io: CashuVaultLink.io(accountHex: me))
        outcomes[me] = outcome
        readAt[me] = started
        if !outcome.readAgain { restored.insert(me) }
        running.remove(me)
        if case .restored = outcome { run(me) }
        return outcome
    }

    /// The own devices whose wallet this device can't see from its Vault
    /// read, so the user is asked about them (G2, G3):
    /// - On a Mac: every other paired device (phones, iPads, other Macs, home
    ///   Vaults). Their catch-ups push `/private` into this Vault, and the
    ///   Mac keeps no stamp of them (G2).
    /// - On an iPhone/iPad: the sibling phones and iPads. A wallet made on
    ///   one reaches the desktop Vault only on its next catch-up, so this
    ///   device's fresh catch-up can still read empty (Tron G3).
    /// Both go once the engine stamps inbound catch-ups (owed before public).
    static func pushInDevices() -> [MeshDevice] {
        #if os(macOS)
        let own = MacFipsMeshService.shared.ownNpub
        return ConfigService.shared.config.meshDevices.filter { $0.npub != own && $0.role != .browser }
        #else
        let own = FipsMeshService.shared.ownMeshNpub ?? FipsMeshService.meshNpubFromKey()
        return FipsMeshDevices.current(ConfigService.shared.config).filter { $0.npub != own && $0.role == .phone }
        #endif
    }

    /// The desktop Vaults (Macs, home Vaults) this device copies `/private`
    /// in from. Only the iPhone/iPad copies in (MeshCopyV2Service); a Mac's
    /// own Vault is read directly.
    static func copyInDesktops() -> [String] {
        #if os(iOS)
        return FipsMeshDevices.current(ConfigService.shared.config)
            .filter { $0.role == .mac || $0.role == .homeVault }
            .map(\.npub)
        #else
        return []
        #endif
    }

    /// The account may read and post `/private` and can sign here: the owner
    /// (when it can sign) or another account with a key or signer
    /// (`HavenConfig.cashuVaultNpubs`).
    static func mayUseVault(_ hex: String) -> Bool {
        guard hex.count == 64 else { return false }
        let config = ConfigService.shared.config
        let ownerCanSign = config.ownerCanSign(hasNcryptsecPassword: NIP49Service.getPasswordFromKeychain() != nil)
        return config.cashuVaultNpubs(ownerCanSign: ownerCanSign).contains { ZapPayer.hex(ofNpub: $0) == hex }
    }
}
