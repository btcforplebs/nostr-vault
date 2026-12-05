import Foundation

/// When an empty Vault or Notes page says "Loading your vault…" (V-A14).
/// It used to come back on every fetch, so an empty page flipped between
/// loading and its empty state each refresh. Now it shows while the relay
/// boots, until the list has been built once, and during the first fetch;
/// later refreshes leave the empty state alone, as Zaps already did.
enum VaultLoadingRule {
    static func showsLoading(isBooting: Bool, hasLoadedOnce: Bool, isFetching: Bool, fetchSettledOnce: Bool) -> Bool {
        isBooting || !hasLoadedOnce || (isFetching && !fetchSettledOnce)
    }
}
