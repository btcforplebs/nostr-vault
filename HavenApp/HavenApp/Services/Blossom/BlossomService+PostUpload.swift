import Foundation
import CryptoKit
import os.log

extension BlossomService {
    /// Where a post's attachment ended up. Three different situations with
    /// three different remedies — they used to share one nil and one message
    /// ("check your connection"), which sent us looking at the network when
    /// the blob was sitting safely in the phone's own relay.
    enum PostUploadOutcome {
        /// An outside server accepted it; this URL goes in the note.
        case hosted(URL)
        /// In this device's relay (and maybe on the home vault), but no outside
        /// server has it yet: there is no link others can open. The post can
        /// wait for one (`MediaPostQueue`). `unreachable` is what was tried.
        case savedOnDevice(unreachable: [String])
        /// In this device's relay, and there is no outside server to try.
        case noOutsideServer
        /// In this device's relay, and every server set up is on the home
        /// network or the mesh: none gives a link others can open.
        case homeServersOnly
        /// In this device's relay, with no server of its own, and the home
        /// vault (the Mac, or a kiosk) that would pass it on did not take it.
        case vaultDidNotTake
        /// Never reached this device's relay.
        case notSavedOnDevice
        /// The vault is off on purpose, so nothing was stored here, and no
        /// outside server took it (`noServer`: none is set up). The file
        /// stays in the post for another try.
        case vaultOff(noServer: Bool)

        /// Whether an outside server may have the blob. One that never
        /// answered can still have taken it.
        var mayBeOutside: Bool {
            switch self {
            case .hosted: return true
            case .savedOnDevice(let tried): return !tried.isEmpty
            case .vaultOff(let noServer): return !noServer
            case .noOutsideServer, .homeServersOnly, .vaultDidNotTake, .notSavedOnDevice: return false
            }
        }
    }

    /// Upload a post attachment: this device's relay first, then the outside
    /// Blossom servers. `skipOutsideServers` saves locally only — used once an
    /// earlier attachment of the same post found every outside server down,
    /// so the rest don't each wait out the same retry. `use`: whose it is in
    /// `BlobsInUse`, for an upload that may be taken back later.
    func uploadForPost(data: Data, sha256: String, contentType: String = "application/octet-stream", skipOutsideServers: Bool = false,
                       use: UUID? = nil, progress: ((Double) -> Void)? = nil) async -> PostUploadOutcome {
        return await uploadAndMirror(source: .data(data), sha256: sha256, contentType: contentType, skipOutsideServers: skipOutsideServers, use: use, progress: progress)
    }

    /// File-based variant that streams the upload from disk — use for large
    /// videos so the file doesn't sit fully in memory during upload.
    func uploadForPost(fileURL: URL, sha256: String, contentType: String = "application/octet-stream", skipOutsideServers: Bool = false,
                       use: UUID? = nil, progress: ((Double) -> Void)? = nil) async -> PostUploadOutcome {
        return await uploadAndMirror(source: .file(fileURL), sha256: sha256, contentType: contentType, skipOutsideServers: skipOutsideServers, use: use, progress: progress)
    }

    /// Send a blob that is already in this device's relay to the outside
    /// servers, returning the first link everyone can open. What
    /// `MediaPostQueue` calls when it retries a waiting post. One pass only —
    /// the queue itself is the retry. A home server that has the blob from an
    /// earlier try isn't sent it again, nor is a server that refused or lost it
    /// moments ago (`BlossomRefusals`; clear those for a fresh start).
    /// `onFileGone`: this device no longer has the blob, so no later try will do.
    /// `waitingSince`: when the post began to wait (`passedOnLink`).
    func hostLocalBlob(sha256: String, contentType: String, use: UUID? = nil, waitingSince: Date? = nil, onFileGone: (() -> Void)? = nil) async -> URL? {
        let configured = await MainActor.run { configService.config.activeBlossomMirrors }
        guard !configured.isEmpty else {
            #if os(iOS)
            return await passedOnLink(sha256: sha256, contentType: contentType, waitingSince: waitingSince)
            #else
            return nil
            #endif
        }
        let servers = BlossomRefusals.shared.worthAsking(configured, sha256: sha256)
        guard servers == configured || !PublicMediaLink.publicServers(servers).isEmpty else {
            appLog("waiting post: every outside server just refused or lost \(sha256.prefix(8)) — not sent again now", level: "WARN")
            return nil
        }
        guard await RelayProcessManager.shared.ensureRelayReady() else {
            appLog("waiting post: this device's relay is not ready yet — will retry", level: "WARN")
            return nil
        }
        let localBase = await localBlossomURL()
        guard let localURL = URL(string: "\(localBase)/\(sha256)") else { return nil }

        // Stream through a temp file: a queued video can be hundreds of MB.
        let tempURL: URL
        do {
            let (downloaded, response) = try await localhostSession.download(from: localURL)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                appLog("waiting post: blob \(sha256.prefix(8)) not readable from this device's relay (HTTP \(code))", level: "ERROR")
                try? FileManager.default.removeItem(at: downloaded)
                // The relay also answers 404 for a file it can't read just now
                // (a locked phone), so the folder has the last word.
                if code == 404 {
                    let folder = await MainActor.run { configService.relayDataDir.appendingPathComponent(configService.config.blossomPath) }
                    if CopiedInDate.storedFile(sha256: sha256, in: folder) == nil { onFileGone?() }
                }
                return nil
            }
            tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("queued-\(sha256)")
            try? FileManager.default.removeItem(at: tempURL)
            try FileManager.default.moveItem(at: downloaded, to: tempURL)
        } catch {
            appLog("waiting post: could not read blob \(sha256.prefix(8)) from this device's relay: \(error.localizedDescription)", level: "ERROR")
            return nil
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let atHome = Set(configured).subtracting(PublicMediaLink.publicServers(configured))
        let auth = await makeUploadAuth(sha256: sha256)
        if let url = await firstHostingMirror(source: .file(tempURL), sha256: sha256, contentType: contentType, mirrors: servers, authBase64: auth, use: use, askFirst: atHome, progress: nil) {
            appLog("waiting post: \(sha256.prefix(8)) now hosted at \(url.absoluteString)")
            return url
        }
        appLog("waiting post: no outside server accepted \(sha256.prefix(8)) yet (\(configured))", level: "WARN")
        return nil
    }

    /// Save media to the local relay and attempt to push to configured external mirrors.
    /// Unlike uploadAndMirror, success is determined by the LOCAL relay upload only —
    /// external mirrors are attempted as a best-effort side effect but do not affect the result.
    /// Use this for "save to my relay" actions (viewer mirror button) rather than compose uploads
    /// where you need an accessible external URL to embed in a note.
    /// - Returns: true if the local relay accepted the upload, false otherwise.
    func saveToLocalRelay(data: Data, sha256: String, contentType: String = "application/octet-stream", mirrorToExternal: Bool = true) async -> Bool {
        return await saveToLocalRelay(source: .data(data), sha256: sha256, contentType: contentType, mirrorToExternal: mirrorToExternal)
    }

    /// File-based variant that streams the upload from disk — use for large videos
    /// so the entire file doesn't sit in memory during upload.
    func saveToLocalRelay(fileURL: URL, sha256: String, contentType: String = "application/octet-stream", mirrorToExternal: Bool = true, progress: ((Double) -> Void)? = nil) async -> Bool {
        return await saveToLocalRelay(source: .file(fileURL), sha256: sha256, contentType: contentType, mirrorToExternal: mirrorToExternal, progress: progress)
    }
}
