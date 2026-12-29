import AVFoundation
import CryptoKit
import Foundation

/// "Publish audio", shared by episodes and songs (F4 design §1a):
/// 1. hash the file on the device, read its type and duration;
/// 2. keep a copy on this device's Vault (skipped over 256 MB);
/// 3. upload once to the first public server in the owner's list that
///    passes the BUD-06 preflight;
/// 4. ask every other server to `PUT /mirror` it (BUD-04), falling back to
///    `PUT /upload` from the file when a server doesn't mirror.
/// One 24242 authorisation, signed by the **owner** (servers bill and
/// whitelist by owner; Blossom URLs are content-addressed, so a show-signed
/// episode can point at them). Rows update as each server answers; the
/// event may go out once one public server has the file
/// (`AudioPublishPlan.canPublish`). Android twin
/// `service/audio/AudioPublishService.kt`.
@MainActor
final class AudioPublishService: ObservableObject {
    @Published private(set) var rows: [String: AudioPublishPlan.Status] = [:]
    @Published private(set) var order: [String] = []
    @Published private(set) var vaultNote: String?

    private let blossom: BlossomService

    init(blossom: BlossomService) {
        self.blossom = blossom
    }

    enum PublishError: Error, Equatable {
        case unreadable
        case notAudio
        case noServer
        case noAuth
        case noServerTookIt
    }

    /// Sends `file` everywhere and returns where it is. Throws only when no
    /// public server has it.
    func publish(file: URL, servers: [String]) async throws -> PublishedAudio {
        guard let mime = AudioPublishPlan.mime(forExtension: file.pathExtension) else { throw PublishError.notAudio }
        guard let (sha, size) = await Self.hash(file) else { throw PublishError.unreadable }
        let duration = await Self.duration(file)
        let targets = AudioPublishPlan.publicServers(servers)
        guard !targets.isEmpty else { throw PublishError.noServer }
        order = targets
        rows = Dictionary(uniqueKeysWithValues: targets.map { ($0, .waiting) })
        guard let auth = await blossom.makeUploadAuth(sha256: sha) else { throw PublishError.noAuth }

        vaultNote = AudioPublishPlan.vaultSkip(size: size)
        var vaultMissed = false
        if vaultNote == nil {
            let saved = await blossom.saveToLocalRelay(fileURL: file, sha256: sha, contentType: mime, mirrorToExternal: false)
            // "The public servers have it" only once one has (below).
            if !saved { vaultMissed = true; vaultNote = "Your Vault didn't take a copy." }
        }

        // Upload once, to the first server that will take it.
        var first: URL?
        for server in targets where first == nil {
            rows[server] = .sending
            let ok = await blossom.preflightCheck(url: server, sha256: sha, contentLength: Int(size),
                                                  contentType: mime, useLocalhostSession: false, authBase64: auth)
            guard ok else { rows[server] = .failed("Refused before upload"); continue }
            if let url = await blossom.uploadToServer(source: .file(file), url: server, sha256: sha, contentType: mime,
                                                      useLocalhostSession: false, authBase64: auth) {
                guard PublicMediaLink.opensForEveryone(url) else { rows[server] = .failed(Self.homeLink); continue }
                rows[server] = .done(url.absoluteString)
                first = url
            } else {
                rows[server] = .failed("Didn't take it")
            }
        }
        guard let source = first else { throw PublishError.noServerTookIt }
        if vaultMissed { vaultNote = "Your Vault didn't take a copy. A public server has it." }

        // Everyone else fetches it from there; the file goes up again only
        // where mirroring isn't offered.
        await withTaskGroup(of: (String, AudioPublishPlan.Status).self) { group in
            for server in targets where rows[server] == .waiting {
                rows[server] = .sending
                group.addTask { [blossom] in
                    switch await blossom.mirrorRequest(server: server, from: source, sha256: sha, authBase64: auth) {
                    case .hosted(let url): return (server, Self.row(url))
                    case .refused(let code): return (server, .failed("Refused (\(code))"))
                    case .unsupported, .failed:
                        if let url = await blossom.uploadToServer(source: .file(file), url: server, sha256: sha, contentType: mime,
                                                                  useLocalhostSession: false, authBase64: auth) {
                            return (server, Self.row(url))
                        }
                        return (server, .failed("Didn't take it"))
                    }
                }
            }
            for await (server, status) in group { rows[server] = status }
        }

        return PublishedAudio(urls: AudioPublishPlan.hostedURLs(order: order, rows: rows), mime: mime,
                              sha256: sha, size: size, duration: duration)
    }

    private nonisolated static let homeLink = "Its link only works on your home network"

    /// A server's answer: its link goes in the event only when everyone can open it.
    private nonisolated static func row(_ link: URL) -> AudioPublishPlan.Status {
        PublicMediaLink.opensForEveryone(link) ? .done(link.absoluteString) : .failed(homeLink)
    }

    /// sha256 and size, streamed so a long episode isn't read into memory.
    nonisolated static func hash(_ file: URL) async -> (String, Int64)? {
        await Task.detached(priority: .userInitiated) { () -> (String, Int64)? in
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            var size: Int64 = 0
            while let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
                size += Int64(chunk.count)
            }
            guard size > 0 else { return nil }
            return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), size)
        }.value
    }

    /// Whole seconds, or nil when AVFoundation can't tell.
    nonisolated static func duration(_ file: URL) async -> Int? {
        guard let time = try? await AVURLAsset(url: file).load(.duration), time.isNumeric else { return nil }
        let s = CMTimeGetSeconds(time)
        return s.isFinite && s > 0 ? Int(s.rounded()) : nil
    }
}
