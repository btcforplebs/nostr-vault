import Foundation

/// What a new address for this Mac's vault does to the owner's public lists.
struct OwnDomainChange: Equatable {
    /// The switch (Public on the web) after the edit.
    let publicOnWeb: Bool?
    /// The lists have to swap the old address for the new one.
    let updatesLists: Bool

    static func from(_ before: HavenConfig, to typed: String) -> OwnDomainChange {
        var after = before
        after.relayURL = typed
        let isSame = before.sanitizedRelayURL.lowercased() == after.sanitizedRelayURL.lowercased()
        if isSame || (before.isLocal && after.isLocal) {
            return OwnDomainChange(publicOnWeb: before.publicOnWeb, updatesLists: false)
        }
        // A first address others could use, and the switch never touched:
        // typing it on the address page is not asking for it to be public. A
        // home-network name or an IP was never listed, so it counts as none.
        let host = before.sanitizedRelayURL
        let neverListed = before.isLocal || HavenConfig.isPrivateNetworkHost(host) || DesktopVaultsEditing.isIPHost(host)
        if before.publicOnWeb == nil, neverListed {
            return OwnDomainChange(publicOnWeb: false, updatesLists: false)
        }
        return OwnDomainChange(publicOnWeb: before.publicOnWeb, updatesLists: before.publicOnWeb ?? true)
    }
}

extension DesktopVaultsLists {
    /// The newest list with the web entries of `old` addresses out and `new`
    /// in, as one change, so the list is signed once and never goes out with
    /// neither. Refused when what is left could not be used.
    static func replacingWeb(_ old: [String], with new: DesktopVault?, in list: DesktopVaultList,
                             tags: [[String]]?, vaults: [DesktopVault]) -> DesktopVaultListChange {
        // Another Vault's address stays, as does one that is already right.
        let others = vaults.filter { $0.id != HavenConfig.thisMacVaultID }.compactMap(\.hostKey)
        let gone = Set(old.compactMap(hostKey)).subtracting(others).subtracting([new?.hostKey].compactMap { $0 })
        let kept = (tags ?? []).filter { tag in webHost(tag, in: list).map { !gone.contains($0) } ?? true }
        var out = kept
        if let new, case .tags(let added) = turningOn(new, path: .web, in: list, tags: kept, vaults: vaults) {
            out = added
        }
        if out != (tags ?? []), !isUsable(out, list: list) { return .refused(list) }
        return .tags(out)
    }
}
