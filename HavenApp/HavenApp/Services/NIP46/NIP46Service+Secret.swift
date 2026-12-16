import Foundation

extension NIP46Service {
    /// A bunker link's `secret` is single-use: once the signer has answered a
    /// connect that carried it, it is spent. Drop it from the live fields,
    /// the stored link and the account's bunker entry, so no later connect
    /// (a retry, a reconnect, a return to the app) sends it again. The signer
    /// already knows this app's client key; later connects need no secret.
    func spendBunkerSecret(accountNpub: String) {
        guard !ConfigService.shared.config.nip46Secret.isEmpty
                || BunkerURI.parse(ConfigService.shared.config.nip46BunkerURI)?.secret.isEmpty == false else { return }
        RelayProcessManager.shared.addLog("NIP-46: the link's one-time secret is used, not sending it again", level: "INFO")
        ConfigService.shared.config.nip46Secret = ""
        ConfigService.shared.config.nip46BunkerURI = Self.withoutSecret(ConfigService.shared.config.nip46BunkerURI)
        if var bunkerCfg = ConfigService.shared.config.accountBunkerConfigs[accountNpub] {
            bunkerCfg.secret = ""
            bunkerCfg.bunkerURI = Self.withoutSecret(bunkerCfg.bunkerURI)
            ConfigService.shared.config.accountBunkerConfigs[accountNpub] = bunkerCfg
        }
        ConfigService.shared.save()
    }

    /// `uri` with its `secret` parameter removed; unparseable text is kept.
    nonisolated static func withoutSecret(_ uri: String) -> String {
        guard var c = URLComponents(string: uri) else { return uri }
        c.queryItems = c.queryItems?.filter { $0.name != "secret" }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url?.absoluteString ?? uri
    }
}
