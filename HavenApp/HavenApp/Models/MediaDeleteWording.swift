import Foundation

/// What the media delete confirmation says, word for word the same as
/// Android's `DeleteBlobConfirmDialog` (one wording on both platforms, Logen
/// 2026-11-05). "This device" fits a phone and a Mac alike.
/// `MediaDeleteWordingTests` fails when the two apps drift apart.
enum MediaDeleteWording {
    static let mirrors = "Removes this file from your media servers. This device and your mobile or desktop vault keep their copies."
    static let everywhere = "Permanently removes this file from this device, your mobile or desktop vault and your media servers. This cannot be undone."

    static let noMirrors = "No mirrors to delete from"

    /// What a Delete from mirrors says, and whether it is a success. A server
    /// left alone because the owner runs it (NIP-11 pubkey) is named, so a
    /// delete that skipped one never reads as plain "Deleted from mirrors".
    /// Same words as Android `mirrorsDeleteMessage` and the web vault's.
    static func mirrorsReport(deleted: [String], failedHosts: [String], skippedHosts: [String]) -> (text: String, ok: Bool) {
        let skipped = skippedLine(skippedHosts)
        func withSkipped(_ text: String) -> String { skipped.isEmpty ? text : "\(text). \(skipped)" }
        if !failedHosts.isEmpty { return (withSkipped("Still on " + joined(failedHosts)), false) }
        if !deleted.isEmpty { return (withSkipped("Deleted from mirrors"), true) }
        return (withSkipped(noMirrors), false)
    }

    /// "Skipped: a (your own vault)", "Skipped: a and b (your own vaults)", or "" for none.
    static func skippedLine(_ hosts: [String]) -> String {
        switch hosts.count {
        case 0: return ""
        case 1: return "Skipped: \(hosts[0]) (your own vault)"
        default: return "Skipped: \(joined(hosts)) (your own vaults)"
        }
    }

    /// "a", "a and b", "a, b and c": the same on every platform and locale.
    static func joined(_ places: [String]) -> String {
        guard places.count > 1 else { return places.first ?? "" }
        return places.dropLast().joined(separator: ", ") + " and " + places[places.count - 1]
    }
}

/// What "copy to your media servers" came to, said as it is: the vault on this
/// device keeping the file is not the same as a server having it.
struct MediaCopyOutcome: Equatable {
    let onServers: Bool
    let message: String

    /// `saved`: how many servers were asked and how many took it; nil when
    /// even the vault didn't keep it.
    init(saved: (asked: Int, took: Int)?) {
        onServers = (saved?.took ?? 0) > 0
        switch saved {
        case nil: message = "Couldn't save to your vault"
        case let (asked, took)? where took > 0:
            message = took == asked ? "Copied to your media servers" : "Copied to \(took) of \(asked) media servers"
        case let (asked, _)?:
            message = asked == 0 ? "Saved in this vault only. No media server was asked."
                : "Saved in this vault only. No media server took it."
        }
    }
}
