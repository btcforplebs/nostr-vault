import Foundation

/// Which accounts' built-in wallets sync with this device's Vault
/// (`CashuVaultSyncer`). The wallet lives in `/private`, so this is the
/// private-readers set the engine enforces (haven-go/whitelist.go
/// privateReaders): the device owner, which the engine always adds and which
/// `vaultPrivateReaderNpubs` leaves out for that reason, plus every other
/// account with a key or signer here. The owner counts only when it can sign
/// here (`ownerCanSign`); a watch-only owner can't AUTH or decrypt.
extension HavenConfig {
    func cashuVaultNpubs(ownerCanSign: Bool) -> [String] {
        let owner = ownerNpub.trimmingCharacters(in: .whitespacesAndNewlines)
        let others = vaultPrivateReaderNpubs
        guard ownerCanSign, !owner.isEmpty else { return others }
        return [owner] + others
    }
}
