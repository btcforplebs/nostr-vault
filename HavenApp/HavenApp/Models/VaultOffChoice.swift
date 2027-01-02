import Foundation

/// Whether the vault is off because its owner wants it off, so nothing may
/// start it on its own: not a launch, a background wake, a mesh copy or an
/// upload's recovery restart. Off on purpose = the owner pressed Stop, or
/// "Start Vault Automatically" is off and nothing has started it in this
/// process. A vault that was running and went down is failing, not off:
/// today's recovery keeps working for it.
enum VaultOffChoice {
    static func isOff(running: Bool, booting: Bool, stoppedByOwner: Bool,
                      autoStart: Bool, startedThisSession: Bool) -> Bool {
        guard !running, !booting else { return false }
        return stoppedByOwner || (!autoStart && !startedThisSession)
    }

    /// Where a post's file goes with the vault off: every media server set
    /// up, else (a phone) the owner's own public server its home vault would
    /// pass it on to. Empty: nowhere, and the post must say so.
    static func uploadServers(mirrors: [String], forwardTo: String?) -> [String] {
        if !mirrors.isEmpty { return mirrors }
        return forwardTo.map { [$0] } ?? []
    }
}
