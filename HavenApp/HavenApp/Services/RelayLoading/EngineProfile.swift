import Foundation

/// A profile's notes through the engine (lane A-L, twin of Android's
/// `relayloading/EngineProfile.kt`). The engine asks the person's write
/// relays from its directory (the public fallback only when they have no
/// list and you opted in), one cursor per relay, and stores the notes in
/// /feed. The profile reads /feed first and keeps it open, so what the
/// engine stores shows as it lands; the next open has it at once.
enum EngineProfile {
    /// The Vault's /feed route, which the profile reads first while the
    /// engine runs; nil otherwise.
    @MainActor static var feedRelay: String? {
        !EngineFallback.active ? ConfigService.shared.config.nostrURL + "/feed" : nil
    }

    /// The engine's page of `pubkey`'s notes older than `until` (unix
    /// seconds), into /feed. nil when the engine couldn't answer.
    static func load(_ pubkey: String, until: Int64) async -> LoadResult? {
        let started = Date()
        let res = await EngineLoads.loadProfile(pubkey: pubkey, until: until)
        LoadTiming.note("profile \(pubkey.prefix(8)) until \(until): stored=\(res?.stored ?? -1) relays=\(res?.relays ?? 0) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return res
    }
}
