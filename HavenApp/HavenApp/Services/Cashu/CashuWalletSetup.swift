import Foundation

/// Makes a new built-in wallet (A3), only through the new-wallet gate
/// (`CashuNewWalletGate`, Tron's G1/G2):
/// 1. The tap is the ask (`askedAt`). Every paired desktop Vault gets a fresh
///    catch-up, and each must end well from a run started after the tap.
/// 2. The Vault is read again after the last one.
/// 3. Only an empty read (and, on a Mac with other devices, the user's word
///    that none of them has a wallet) lets it go on: the chosen mints are
///    added first, then the wallet key is made, then the Vault copy is sent.
/// Any wallet found on the way is restored instead, never replaced.
/// Android twin: `service/cashu/CashuWalletSetup.kt` (D3).
@MainActor
final class CashuWalletSetup: ObservableObject {
    enum Stage: Equatable {
        case idle
        /// Catching up with these desktop Vaults (names).
        case catchingUp([String])
        case reading
        case creating
        /// Made, with the mints that answered.
        case created([String])
        /// A wallet was already there and came back from the Vault.
        case foundExisting
        /// Stopped, with the plain reason.
        case stopped(String)

        var busy: Bool {
            switch self {
            case .catchingUp, .reading, .creating: return true
            default: return false
            }
        }
    }

    @Published private(set) var stage: Stage = .idle

    /// How long to wait for the desktop catch-ups before giving up.
    static let catchUpWait: TimeInterval = 180
    /// A catch-up that ended without a good stamp is asked again this often.
    static let askAgainEvery: TimeInterval = 15

    func create(mints: [String], othersCleared: Bool) async {
        guard !stage.busy, MintRecommendations.canCreate(chosen: Set(mints)) else { return }
        let me = ZapPayer.activeAccountHex()
        guard CashuVaultSyncer.mayUseVault(me) else {
            stage = .stopped("This account can't keep a wallet here. It needs its key or signer on this device.")
            return
        }
        let askedAt = Int(Date().timeIntervalSince1970)

        // 1. A fresh catch-up with each desktop Vault (G1).
        if let reason = await catchUp(askedAt: askedAt) {
            stage = .stopped(reason)
            return
        }
        guard ZapPayer.activeAccountHex() == me else { stage = .idle; return }

        // 2. Read the Vault again, after them.
        stage = .reading
        let outcome = await CashuVaultSyncer.shared.readNow(accountHex: me)
        switch outcome {
        case .restored:
            WalletState.shared.refresh()
            stage = .foundExisting
            return
        case .noWallet:
            break
        default:
            stage = .stopped(Self.line(outcome))
            return
        }
        guard CashuVaultSyncer.shared.mayCreateWallet(accountHex: me, askedAt: askedAt, othersCleared: othersCleared) else {
            stage = .stopped("Your other devices haven't all checked in yet, so a wallet can't be made safely. Try again.")
            return
        }

        // 3. Mints first, then the key: a failed set-up leaves no wallet.
        stage = .creating
        do {
            let wallet = try CashuWalletService.wallet(accountHex: me, create: true)
            var added: [String] = []
            var lastError: Error?
            // The engine saves a mint before loading its keysets, so a mint
            // whose keysets fail stays in the wallet (Tron M1 on #3532): take
            // out any such mint this set-up brought in, never one that was
            // there before. RemoveMint refuses a mint holding money.
            let before = Set(try await wallet.mints())
            for mint in mints {
                do {
                    added.append(try await wallet.addMint(mint).url)
                } catch {
                    lastError = error
                }
            }
            // Compare in the engine's own URL form on both sides (Tron low):
            // whatever the wallet holds now that it didn't before, and that
            // didn't add cleanly, is a keyless mint this set-up left behind.
            if let now = try? await wallet.mints() {
                for url in Set(now).subtracting(before).subtracting(added) {
                    try? await wallet.run("remove_mint", ["mint": url])
                }
            }
            guard !added.isEmpty else {
                await CashuWalletService.discardUnfinished(accountHex: me)
                let why = (lastError as? CashuError)?.message ?? lastError?.localizedDescription ?? ""
                stage = .stopped("None of the mints you picked answered, so no wallet was made. \(why)")
                return
            }
            // Ask the Vault once more right before the key (Tron L1): adding
            // mints takes seconds, and a catch-up can land a wallet in that gap.
            let step = await CashuVaultSync.beforeWalletKey(accountHex: me, io: CashuVaultLink.io(accountHex: me))
            guard step == .makeKey, ZapPayer.activeAccountHex() == me else {
                await CashuWalletService.discardUnfinished(accountHex: me)
                switch step {
                case .makeKey:
                    stage = .idle  // the account changed under us
                case .cantReachVault:
                    stage = .stopped(Self.line(.cantReachVault))
                case .walletOnVault:
                    let found = await CashuVaultSyncer.shared.readNow(accountHex: me)
                    if case .restored = found {
                        WalletState.shared.refresh()
                        stage = .foundExisting
                    } else {
                        stage = .stopped(found == .noWallet ? Self.line(.cantReachVault) : Self.line(found))
                    }
                }
                return
            }
            try await wallet.run("create_wallet_key")
            CashuVaultSyncer.shared.walletChanged(accountHex: me)
            WalletState.shared.refresh()
            stage = .created(added)
        } catch {
            stage = .stopped("The wallet couldn't be made: \(error.localizedDescription)")
        }
    }

    func reset() { if !stage.busy { stage = .idle } }

    /// Asks a catch-up of every paired desktop Vault and waits for each to
    /// end well from a run started at or after `askedAt`. nil when all did;
    /// otherwise why not.
    private func catchUp(askedAt: Int) async -> String? {
        let desktops = CashuVaultSyncer.copyInDesktops()
        guard !desktops.isEmpty else { return nil }
        let mesh = MeshCopyV2Service.shared
        let names = Self.names()
        let never = desktops.filter { mesh.syncState.lastAt[$0] == nil }
        if let first = never.first {
            return "Copy your Vault from \(names[first] ?? "your desktop Vault") first (Settings › Your Devices), so we can check it has no wallet."
        }
        let started = Date()
        var askedAgain: [String: Date] = [:]
        while true {
            let waiting = CashuNewWalletGate.waitingFor(readAt: nil, askedAt: askedAt, desktops: desktops,
                                                        caughtUp: CashuVaultSyncer.catchUps())
            if waiting.isEmpty { return nil }
            stage = .catchingUp(waiting.map { names[$0] ?? "your desktop Vault" })
            if Date().timeIntervalSince(started) > Self.catchUpWait {
                let who = waiting.map { names[$0] ?? "your desktop Vault" }.joined(separator: ", ")
                return "Couldn't check in with \(who). Make sure it's on and Nostr Vault is open, then try again."
            }
            // Ask (again) those not running or queued: the first time, or a
            // run that ended without a good stamp, every so often.
            let state = mesh.syncState
            let idle = waiting.filter { $0 != state.running && !state.queued.contains($0) }
            let due = idle.filter { askedAgain[$0].map { Date().timeIntervalSince($0) >= Self.askAgainEvery } ?? true }
            if !due.isEmpty {
                mesh.catchUpNow(due)
                // Queued or not (relay down), the next ask waits its turn.
                for peer in due { askedAgain[peer] = Date() }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private static func names() -> [String: String] {
        #if os(iOS)
        let devices = FipsMeshDevices.current(ConfigService.shared.config)
        #else
        let devices = ConfigService.shared.config.meshDevices
        #endif
        return Dictionary(devices.map { ($0.npub, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    /// Why a read that wasn't empty stops set-up (never "make a new one").
    static func line(_ outcome: CashuRestoreOutcome) -> String {
        switch outcome {
        case .cantReachVault: return "Can't reach your Vault yet, so we can't check for a wallet. Try again in a moment."
        case .cantOpen(let why): return "\(why) Your wallet is there but can't be opened, so no new one was made."
        case .keyConflict: return "Your Vault holds a different wallet than this device. Nothing was changed."
        case .failed(let code): return "Couldn't read your Vault (\(code)). Try again."
        case .noWallet, .restored: return ""
        }
    }
}
