import Foundation
import CryptoKit
import os.log

extension BlossomService {
    /// Push a locally-stored blob to configured external mirrors.
    /// Downloads the blob from the local relay, then re-uploads to each external mirror.
    /// `only` limits the upload to those servers (the ones missing the blob);
    /// nil means every configured server.
    func pushLocalToMirrors(sha256: String, only: [String]? = nil) async -> Bool {
        await BlobsInUse.shared.claim(sha256, by: UUID())
        let port = await MainActor.run { configService.config.relayPort }
        #if os(macOS)
        let localURLStr = "http://127.0.0.1:\(port)/\(sha256)"
        #else
        let localURLStr = "https://localhost:\(port)/\(sha256)"
        #endif

        guard let localURL = URL(string: localURLStr) else {
            logger.error("pushLocalToMirrors: invalid local URL for \(sha256.prefix(8))")
            return false
        }

        do {
            let (data, response) = try await localhostSession.data(from: localURL)
            guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
                logger.error("pushLocalToMirrors: failed to read blob \(sha256.prefix(8)) from local relay")
                return false
            }

            let contentType = httpResponse.mimeType ?? "application/octet-stream"
            // The blob is already on this device, so upload only to the outside
            // servers. Success means at least one of them accepted it — going
            // through saveToLocalRelay returned true even when every mirror
            // failed, because its result is the local save's.
            let configured = await MainActor.run { configService.config.activeBlossomMirrors }
            let mirrors = only.map { wanted in configured.filter { wanted.contains($0) } } ?? configured
            guard !mirrors.isEmpty else {
                logger.error("pushLocalToMirrors: no outside Blossom server configured")
                return false
            }
            let auth = await makeUploadAuth(sha256: sha256)
            let accepted = await mirrorUploadPass(source: .data(data), sha256: sha256, contentType: contentType, mirrors: mirrors, authBase64: auth, progress: nil)
            if !accepted.isEmpty && accepted.count < mirrors.count {
                // Count, not hosts: a server may answer with a CDN URL whose
                // host differs from the one configured.
                let message = "Copied to \(accepted.count) of \(mirrors.count) media servers"
                await MainActor.run {
                    ErrorNotificationManager.shared.show(message, icon: "exclamationmark.icloud.fill", style: .warning)
                }
            }
            if let first = accepted.first {
                await noteFileUploaded(sha256: sha256, contentType: contentType, size: data.count,
                                       servers: HomeVaultLogic.fileNoteServers(configured: mirrors, hosted: first))
            }
            return !accepted.isEmpty
        } catch {
            logger.error("pushLocalToMirrors: error reading local blob: \(error.localizedDescription)")
            return false
        }
    }

    /// `use`: whose upload it is in `BlobsInUse`, for one that may be taken
    /// back; without it the blob counts as used from here on.
    func uploadAndMirror(source: UploadSource, sha256: String, contentType: String, skipOutsideServers: Bool, use: UUID?,
                         progress: ((Double) -> Void)?) async -> PostUploadOutcome {
        let use = use ?? UUID()
        await BlobsInUse.shared.claim(sha256, by: use)
        // One signature for this blob, reused by the local save, the preflight,
        // every retry and every mirror. nil means the key is genuinely
        // unavailable after three tries — each call below then signs its own,
        // which will fail the same way but keeps the failure local.
        let auth = await makeUploadAuth(sha256: sha256)

        // The owner turned the vault off: no local step and no restart, the
        // file goes straight to the outside servers.
        if await MainActor.run(body: { RelayProcessManager.shared.isOffByChoice }) {
            return await uploadWithVaultOff(source: source, sha256: sha256, contentType: contentType,
                                            skipOutsideServers: skipOutsideServers, authBase64: auth, use: use, progress: progress)
        }

        // Step 1: Upload to local Blossom first (with restart recovery)
        guard await uploadToLocalWithRecovery(source: source, sha256: sha256, contentType: contentType, authBase64: auth) != nil else {
            logger.error("uploadAndMirror: failed to upload to local relay after recovery attempt")
            appLog("post upload FAILED at stage 1 of 2 — the blob never reached this device's own relay", level: "ERROR")
            return .notSavedOnDevice
        }
        // Taken back meanwhile: it goes no further than this device.
        guard !Task.isCancelled else { return .savedOnDevice(unreachable: []) }

        // Step 2: Get mirrors on main actor
        let mirrors = await MainActor.run {
            configService.config.activeBlossomMirrors
        }

        // Those whose link a post may carry; the others only get their copy.
        let outside = PublicMediaLink.publicServers(mirrors)

        logger.info("Found \(mirrors.count) configured Blossom mirrors: \(mirrors)")

        #if os(iOS)
        // A copy for the owner's home vault (a kiosk phone, or the Mac set by
        // mesh npub). With no server on this phone, the vault passes it on to
        // the owner's public server from their 10063, which the note links.
        let signer = await MainActor.run { nostrService.activeHexPubkey }
        let forwardTo = await MainActor.run {
            HomeVaultLogic.forwardServer(phoneMirrors: mirrors, ownerServerList: nostrService.serverLists[signer] ?? [])
        }
        let size = source.byteCount
        let toHomeVault = await MainActor.run {
            HomeVaultSender.shared.enqueue(blobSha256: sha256, contentType: contentType, signer: signer, byteCount: size, forwardTo: forwardTo)
        }
        #else
        let toHomeVault = false
        #endif

        guard !mirrors.isEmpty else {
            #if os(iOS)
            if let forwardTo {
                // The fix is the vault (is the app open?), not adding a server (2026-10-21).
                guard toHomeVault, await HomeVaultSender.shared.ensureOnVault(sha256: sha256) else {
                    appLog("post upload stopped at stage 2 of 2 — saved on this device; the home vault did not take it to pass on to \(forwardTo)", level: "ERROR")
                    return .vaultDidNotTake
                }
                // The vault passes it on within seconds when it can. Until the
                // public server has it, its link opens for nobody.
                for wait in skipOutsideServers ? [0] : [0, 2, 3, 5] as [UInt64] {
                    try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                    guard !Task.isCancelled else { break }
                    if let link = await passedOnLink(sha256: sha256, contentType: contentType) {
                        appLog("post upload ok — the home vault passed it on to \(forwardTo)")
                        await noteFileUploaded(sha256: sha256, contentType: contentType, size: source.byteCount, servers: [forwardTo])
                        return .hosted(link)
                    }
                }
                await noteFileUploadedIfVaultHasIt(sha256: sha256, contentType: contentType, size: source.byteCount, toHomeVault: true)
                appLog("post upload paused at stage 2 of 2 — on the home vault, not on \(forwardTo) yet; the post will wait for it", level: "WARN")
                return .savedOnDevice(unreachable: [forwardTo])
            }
            #endif
            appLog("post upload stopped at stage 2 of 2 — saved on this device, but no outside Blossom server is configured" + (toHomeVault ? " and the home vault did not confirm it" : ""), level: "ERROR")
            return .noOutsideServer
        }

        if skipOutsideServers {
            appLog("saved \(sha256.prefix(8)) on this device only — an earlier attachment found every outside server down")
            await noteFileUploadedIfVaultHasIt(sha256: sha256, contentType: contentType, size: source.byteCount, toHomeVault: toHomeVault)
            return outside.isEmpty ? .homeServersOnly : .savedOnDevice(unreachable: outside)
        }

        // Step 3: Upload to every server at once and post as soon as ONE that
        // everyone can reach has it. The others keep uploading in the
        // background; a server that fails or hangs can't hold the post.
        BlossomRefusals.shared.clear(sha256: sha256)
        let copies = PublicMediaLink.Copies()
        var hostedURL = await firstHostingMirror(source: source, sha256: sha256, contentType: contentType, mirrors: mirrors, authBase64: auth, use: use, copies: copies, progress: progress)

        // A sleeping mirror host (e.g. the Mac relay over LAN/Tailscale) is often
        // woken *by* the first pass's connection attempts (wake-on-network) but
        // isn't up fast enough to serve it. Wait and ask the ones that didn't
        // take it once more before handing the post to the queue. One that
        // refused or lost the file is awake and would do the same again.
        let missed = BlossomRefusals.shared.worthAsking(copies.missing(from: mirrors), sha256: sha256)
        if hostedURL == nil, MediaPostRetry.worthSecondPass(again: missed, outside: outside), !Task.isCancelled {
            logger.warning("No public link yet — retrying once in 10s in case a sleeping host is still waking")
            appLog("first mirror pass gave no public link; not taken by \(missed) — retrying those once in 10s", level: "WARN")
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            hostedURL = await firstHostingMirror(source: source, sha256: sha256, contentType: contentType, mirrors: missed, authBase64: auth, use: use, copies: copies, progress: progress)
        }

        // Taken back while it went up: no file note, and no other way out for it.
        guard !Task.isCancelled else { return hostedURL.map { .hosted($0) } ?? .savedOnDevice(unreachable: outside) }

        if let externalURL = hostedURL {
            logger.info("Using external Blossom mirror: \(externalURL.absoluteString)")
            appLog("post upload ok — mirrored to \(externalURL.absoluteString)")
            await noteFileUploaded(sha256: sha256, contentType: contentType, size: source.byteCount,
                                   servers: HomeVaultLogic.fileNoteServers(configured: mirrors, hosted: externalURL))
            return .hosted(externalURL)
        }

        await noteFileUploadedIfVaultHasIt(sha256: sha256, contentType: contentType, size: source.byteCount, toHomeVault: toHomeVault)
        guard !outside.isEmpty else {
            appLog("post upload stopped at stage 2 of 2 — saved on this device, but every media server is on the home network or the mesh, so there is no link others can open", level: "ERROR")
            return .homeServersOnly
        }
        appLog("post upload paused at stage 2 of 2 — saved on this device, no outside server accepted it after two passes; the post will wait for one", level: "WARN")
        return .savedOnDevice(unreachable: outside)
    }

    #if os(iOS)
    /// For a phone with no media server of its own, whose home vault passes
    /// its files on: the link at the owner's public server, once that server
    /// really has the file; nil until then.
    /// `waitingSince`: when the post began to wait. After a while the phone
    /// puts the file up itself (`forwardFallbackDelay`).
    func passedOnLink(sha256: String, contentType: String, waitingSince: Date? = nil) async -> URL? {
        let server = await MainActor.run {
            HomeVaultLogic.forwardServer(phoneMirrors: configService.config.activeBlossomMirrors,
                                         ownerServerList: nostrService.serverLists[nostrService.activeHexPubkey] ?? [])
        }
        guard let server, let link = HomeVaultLogic.publicBlobURL(server: server, sha256: sha256, contentType: contentType) else { return nil }
        if await checkPresence(mirror: server, sha256: sha256, session: BlossomPromptSession.shared) == .present { return link }
        guard HomeVaultLogic.phoneUploadsItself(waitingSince: waitingSince, now: Date()),
              await mirrorFromLocal(sha256: sha256, contentType: contentType, server: server) else { return nil }
        return link
    }

    /// One more public upload of a blob this phone already holds, to `server`,
    /// the one the note names. True once that server has it; another server
    /// alone leaves the link dead.
    func mirrorFromLocal(sha256: String, contentType: String, server: String?) async -> Bool {
        guard let server else { return false }
        // The vault may have passed it on already (photos through the Mac):
        // never send the same photo up twice over mobile data.
        if await checkPresence(mirror: server, sha256: sha256) == .present {
            appLog("home-vault-only \(sha256.prefix(8)) is already on \(server)")
            return true
        }
        guard let file = await HomeVaultTransport.localBlobFile(sha256: sha256) else { return false }
        defer { try? FileManager.default.removeItem(at: file) }
        let auth = await makeUploadAuth(sha256: sha256)
        let urls = await mirrorUploadPass(source: .file(file), sha256: sha256, contentType: contentType, mirrors: [server], authBase64: auth, progress: nil)
        // One server asked, so any result is that server taking it. The URL it
        // returns is its descriptor's, which may name a CDN host (Tron, #473).
        let done = !urls.isEmpty
        if done { appLog("home-vault-only \(sha256.prefix(8)) is now on \(server), where the note links it") }
        return done
    }
    #endif

    /// One concurrent BUD-02 upload pass over all configured mirrors.
    /// Returns the URLs of every mirror that accepted the blob, in the order
    /// the servers are configured. Waits for all of them: for pushes that
    /// report how many servers took a blob, not for posting.
    func mirrorUploadPass(source: UploadSource, sha256: String, contentType: String, mirrors: [String], authBase64: String?, progress: ((Double) -> Void)?) async -> [URL] {
        logger.debug("Attempting to mirror to: \(mirrors.description)")
        return await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, mirrorURL) in mirrors.enumerated() {
                group.addTask {
                    (index, await self.uploadToMirror(source: source, sha256: sha256, contentType: contentType, mirror: mirrorURL, authBase64: authBase64, progress: index == 0 ? progress : nil))
                }
            }
            var successfulMirrors: [(index: Int, url: URL)] = []
            for await (index, result) in group {
                if let url = result { successfulMirrors.append((index, url)) }
            }
            return successfulMirrors.sorted { $0.index < $1.index }.map(\.url)
        }
    }

    /// Uploads to every mirror at once and returns the first link everyone can
    /// open (`PublicMediaLink`): a home server gets its copy, but its link is
    /// never the answer. The post doesn't wait for the rest, which finish in
    /// the background. nil once every mirror has finished without one.
    /// `use` as in `uploadAndMirror`; `copies` hears which mirrors took it.
    /// `askFirst`: home servers that may have it already; each is asked in its
    /// own upload, so one that doesn't answer holds up no other.
    func firstHostingMirror(source: UploadSource, sha256: String, contentType: String, mirrors: [String], authBase64: String?,
                            use: UUID? = nil, copies: PublicMediaLink.Copies = PublicMediaLink.Copies(), askFirst: Set<String> = [], progress: ((Double) -> Void)?) async -> URL? {
        await BlobsInUse.shared.claim(sha256, by: use ?? UUID())
        // The stragglers outlive this call, so they read their own link to a
        // file source: the caller deletes its temp file once the post is out.
        var raceSource = source
        var raceFile: URL?
        if case .file(let fileURL) = source {
            let link = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-race-\(UUID().uuidString)")
            if (try? FileManager.default.linkItem(at: fileURL, to: link)) != nil
                || (try? FileManager.default.copyItem(at: fileURL, to: link)) != nil {
                raceSource = .file(link)
                raceFile = link
            }
        }
        let source = raceSource
        return await RunningUploads.shared.track(sha256) { group in
            await PublicMediaLink.first(servers: mirrors, copies: copies, running: group, onLate: { index, url in
                if let url {
                    self.appLog("background mirror ok — \(mirrors[index]) also has \(sha256.prefix(8)): \(url.absoluteString)")
                }
            }, onAllDone: {
                if let raceFile { try? FileManager.default.removeItem(at: raceFile) }
            }, upload: { index, mirrorURL in
                if askFirst.contains(mirrorURL), await self.checkPresence(mirror: mirrorURL, sha256: sha256, session: BlossomPromptSession.shared) == .present { return nil }
                return await self.uploadToMirror(source: source, sha256: sha256, contentType: contentType, mirror: mirrorURL, authBase64: authBase64, progress: index == 0 ? progress : nil)
            })
        }
    }

    /// BUD-06 preflight, then the BUD-02 upload, to one mirror.
    private func uploadToMirror(source: UploadSource, sha256: String, contentType: String, mirror mirrorURL: String, authBase64: String?, progress: ((Double) -> Void)?) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let useLocalSession = URL(string: mirrorURL).map { isLocalhost($0) } ?? false
        // BUD-06: Preflight check — skip mirror if server rejects
        let accepted = await preflightCheck(
            url: mirrorURL, sha256: sha256,
            contentLength: source.byteCount, contentType: contentType,
            useLocalhostSession: useLocalSession, authBase64: authBase64
        )
        guard accepted else {
            logger.info("BUD-06: Skipping mirror \(mirrorURL) — preflight rejected")
            return nil
        }
        let result = await uploadToServer(source: source, url: mirrorURL, sha256: sha256, contentType: contentType, useLocalhostSession: useLocalSession, authBase64: authBase64, progress: progress)
        if let result {
            logger.info("Mirror upload succeeded for \(mirrorURL): \(result.absoluteString)")
        } else {
            logger.warning("Mirror upload failed for \(mirrorURL)")
        }
        return result
    }

    /// Fire a cheap unauthenticated HEAD at every configured mirror so sleeping
    /// hosts (notably a Mac relay woken via wake-on-network / the Bonjour sleep
    /// proxy) start waking as soon as the composer opens, instead of during the
    /// post itself. Responses are ignored — this is connection warming only.
    func prewarmMirrors() async {
        let mirrors = await MainActor.run { configService.config.activeBlossomMirrors }
        guard !mirrors.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for mirror in mirrors {
                guard let url = URL(string: mirror) else { continue }
                group.addTask {
                    var request = URLRequest(url: url)
                    request.httpMethod = "HEAD"
                    request.timeoutInterval = 20
                    let session = self.isLocalhost(url) ? self.localhostSession : self.remoteSession
                    _ = try? await session.data(for: request)
                }
            }
        }
    }
}

extension BlossomService {
    /// Tell the owner's `/files` this device put `sha256` on `servers`, so
    /// their other open Media tabs show it (FileNotesOutbox).
    func noteFileUploaded(sha256: String, contentType: String, size: Int, servers: [String]) async {
        await MainActor.run {
            FileNotesOutbox.uploaded(sha256: sha256, mime: contentType, size: size, servers: servers)
        }
    }

    /// Saved here but on no media server: a note names no server, which means
    /// the vault holds it: on the Mac (it is the vault), or on a phone whose
    /// media vault was given it.
    func noteFileUploadedIfVaultHasIt(sha256: String, contentType: String, size: Int, toHomeVault: Bool) async {
        #if os(macOS)
        await noteFileUploaded(sha256: sha256, contentType: contentType, size: size, servers: [])
        #else
        if toHomeVault { await noteFileUploaded(sha256: sha256, contentType: contentType, size: size, servers: []) }
        #endif
    }
}
