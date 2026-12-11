import Foundation

/// Whether the wallet screens (A3) may make a new wallet for an account
/// (design §2 "never create a second 17375"). A new wallet key's 17375 would
/// copy over the real one on every Vault, and nutzaps locked to the old key
/// could no longer be spent, so this waits for every place the wallet could be.
///
/// The Vault this device reads is its own relay at 127.0.0.1. Its `/private`
/// only holds what the mesh copy has brought so far, so an empty answer alone
/// proves nothing. Tron's holes on the first gate (RESEARCH/
/// NV_CASHU_A3_NEW_WALLET_GATE_HOLES.md):
/// - G1: any past copy stamp counted, even a catch-up that failed for good,
///   and a week-old one missed a wallet made on the Mac yesterday. Now the
///   user's "Create wallet" tap (`askedAt`) asks a fresh catch-up of every
///   paired desktop Vault; each must END WELL (`done`, never a failure) from
///   a run STARTED at or after the tap, and the Vault is read again after the
///   last one ended. Only then does an empty read count.
/// - G2: a Mac copies in from nobody, but its phones push `/private` to it in
///   their catch-ups, and the Mac keeps no stamp of those. So on a Mac with a
///   paired phone or iPad the read alone can't be trusted: the user must say
///   none of them has a wallet (`phonesCleared`), after being told to tap
///   Sync now on each one first (opening the app only syncs when one is due,
///   Tron M1).
/// - G3: the same holds on an iPhone/iPad for its sibling phones and iPads:
///   a wallet made on one reaches the desktop only on its next catch-up, so
///   they are asked about too (`phones`). The real fix for G2/G3 is an
///   engine stamp of inbound catch-ups; owed before a public release.
/// Pure, so CashuWalletTests checks it.
enum CashuNewWalletGate {
    /// One finished catch-up (MeshCopyV2.Record.CaughtUp, kept separate so
    /// this file builds on its own in CashuWalletTests).
    struct CatchUp: Equatable {
        var from: Int
        var at: Int
    }

    /// - outcome: the last restore's outcome for the account.
    /// - readAt: when that restore read the Vault (Unix s).
    /// - askedAt: when the user asked to make a wallet (Unix s).
    /// - desktops: npubs of the paired desktop Vaults this device copies from.
    /// - caughtUp: each device's last catch-up that ended `done`.
    /// - phones: the own devices the Vault read can't vouch for (on a Mac every
    ///   other paired device, on an iPhone/iPad the sibling phones and iPads).
    /// - phonesCleared: the user said none of `phones` holds a wallet.
    static func allows(_ outcome: CashuRestoreOutcome?, readAt: Int?, askedAt: Int?,
                       desktops: [String], caughtUp: [String: CatchUp],
                       phones: [String] = [], phonesCleared: Bool = false) -> Bool {
        guard outcome == .noWallet, let readAt, let askedAt, readAt >= askedAt else { return false }
        guard phones.isEmpty || phonesCleared else { return false }
        return waitingFor(readAt: readAt, askedAt: askedAt, desktops: desktops, caughtUp: caughtUp).isEmpty
    }

    /// The desktop Vaults without a good catch-up started at or after
    /// `askedAt` and ended at or before `readAt` (nil `readAt`: not read yet,
    /// so only the start counts).
    static func waitingFor(readAt: Int?, askedAt: Int?, desktops: [String],
                           caughtUp: [String: CatchUp]) -> [String] {
        desktops.filter { npub in
            guard let askedAt, let done = caughtUp[npub], done.from >= askedAt else { return true }
            if let readAt { return done.at > readAt }
            return false
        }
    }
}
