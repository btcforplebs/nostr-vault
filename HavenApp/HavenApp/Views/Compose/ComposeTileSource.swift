import Foundation
import AVFoundation

/// Where a strip tile's video or audio plays from when Play is tapped.
enum ComposeTileSource: Equatable {
    /// Ready to hand to a player.
    case ready(URL)
    /// Only on the mesh and not cached here yet: read it over the mesh first.
    case fetchOverMesh
    /// Only on the mesh, not cached, and nothing to ask the mesh for.
    case unavailable

    /// - Parameters:
    ///   - url: the local file before the upload, the link after it.
    ///   - isMeshOnly: only the mesh can reach `url` (a `.fips` vault on iOS).
    ///   - cached: a playable local copy of `url`, if there is one.
    ///   - canFetch: there is an author whose server list names the vault.
    static func resolve(url: URL, isMeshOnly: Bool, cached: URL?, canFetch: Bool) -> ComposeTileSource {
        if url.isFileURL || !isMeshOnly { return .ready(url) }
        if let cached { return .ready(cached) }
        return canFetch ? .fetchOverMesh : .unavailable
    }
}

/// Follows a player's own play/pause state, so the tile shows Play again when
/// something outside the strip pauses it: a call, Siri, an alarm, another app.
final class PlayerPauseWatch {
    private var token: NSKeyValueObservation?

    /// `onChange` runs on the main queue with the player it was made for, so a
    /// late call for a player that has since been replaced can be told apart.
    init(_ player: AVPlayer, onChange: @escaping (AVPlayer, Bool) -> Void) {
        token = player.observe(\.timeControlStatus, options: [.new]) { player, _ in
            let playing = Self.isPlaying(player.timeControlStatus)
            DispatchQueue.main.async { onChange(player, playing) }
        }
    }

    /// Waiting to play (buffering) still counts as playing: the user asked
    /// for it and it will start by itself.
    static func isPlaying(_ status: AVPlayer.TimeControlStatus) -> Bool {
        status != .paused
    }

    func invalidate() {
        token?.invalidate()
        token = nil
    }

    deinit { token?.invalidate() }
}
