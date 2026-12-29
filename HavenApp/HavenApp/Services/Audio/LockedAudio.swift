import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers

/// An encrypted audio file from a message (`DMFile`) on the app's player.
/// Play fetches it, checks its size and hash and opens it as a locked photo is.
/// The opened sound is only ever in memory, held here until the player moves
/// on, and the player knows it by a hash, so neither the link nor its key
/// reaches the lock screen. Android twin: `LockedAudio.kt`.
@MainActor
final class LockedAudio: ObservableObject {
    /// The one being fetched and opened, or the one that `failed`.
    struct Opening: Equatable {
        let id: String
        var failed = false
    }

    /// The app's one player, as far as this needs it.
    struct Player {
        var currentID: () -> String?
        var play: (_ id: String) -> Void
        var toggle: () -> Void
    }

    @Published private(set) var opening: Opening?
    private var held: (id: String, sound: SoundInMemory)?
    private var job: Task<Void, Never>?
    private let player: Player
    private let open: (DMFile.Sealed) async throws -> Data

    init(player: Player, open: @escaping (DMFile.Sealed) async throws -> Data) {
        self.player = player
        self.open = open
    }

    nonisolated static let scheme = "nvdm-audio"

    nonisolated static func id(_ sealed: DMFile.Sealed) -> String { scheme + "://" + DMFile.openedName(sealed) }

    /// Plays it, or pauses or resumes it; while it is being opened, stops that.
    func tap(_ sealed: DMFile.Sealed) {
        let id = Self.id(sealed)
        let wasOpening = opening == Opening(id: id)
        job?.cancel()
        opening = nil
        if player.currentID() == id { return player.toggle() }
        if wasOpening { return }
        opening = Opening(id: id)
        let before = player.currentID()
        job = Task {
            let plain = try? await open(sealed)
            guard !Task.isCancelled else { return }
            guard let plain, !plain.isEmpty else {
                opening = Opening(id: id, failed: true)
                return
            }
            opening = nil
            // Something else was started or stopped meanwhile: that was the later wish.
            guard player.currentID() == before else { return }
            held = (id, SoundInMemory(plain, mime: sealed.mime))
            player.play(id)
        }
    }

    /// The player's item for `url`; nil for one that isn't held here.
    func item(for url: URL) -> AVPlayerItem? {
        guard url.scheme == Self.scheme, let held, held.id == url.absoluteString else { return nil }
        return AVPlayerItem(asset: held.sound.asset(at: url))
    }

    /// The player is on another item now, or on none: the opened sound goes.
    func playerMoved() {
        if let held, held.id != player.currentID() { self.held = nil }
    }

    var isHolding: Bool { held != nil }
}

/// Hands AVFoundation bytes that are nowhere on disk. The asset keeps only a
/// weak hold of it, so whoever plays the asset keeps this.
final class SoundInMemory: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let bytes: Data
    private let type: String
    private let queue = DispatchQueue(label: "locked-audio")

    init(_ bytes: Data, mime: String) {
        self.bytes = bytes
        type = (UTType(mimeType: mime.lowercased(), conformingTo: .audio) ?? .audio).identifier
    }

    func asset(at url: URL) -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = type
            info.contentLength = Int64(bytes.count)
            info.isByteRangeAccessSupported = true
        }
        if let wanted = request.dataRequest {
            let start = min(max(0, Int(wanted.requestedOffset)), bytes.count)
            let end = wanted.requestsAllDataToEndOfResource ? bytes.count : min(bytes.count, start + wanted.requestedLength)
            // As slices of a megabyte: AVFoundation copies what it is given.
            var at = start
            while at < end, !request.isCancelled {
                let next = min(end, at + 1_048_576)
                wanted.respond(with: bytes.subdata(in: at..<next))
                at = next
            }
        }
        request.finishLoading()
        return true
    }
}
