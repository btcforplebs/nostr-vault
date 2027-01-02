import Foundation
import os.log

extension BlossomService {
    /// A post's file while the owner has the vault off (VaultOffChoice):
    /// straight to the outside servers, never this device's vault, which
    /// stays off. Nothing is stored here, so a file no server took stays in
    /// the post for another try rather than waiting in the queue.
    func uploadWithVaultOff(source: UploadSource, sha256: String, contentType: String, skipOutsideServers: Bool,
                            authBase64: String?, use: UUID, progress: ((Double) -> Void)?) async -> PostUploadOutcome {
        let mirrors = await MainActor.run { configService.config.activeBlossomMirrors }
        #if os(iOS)
        // No server on this phone: the owner's public server the home vault
        // would have passed it on to.
        let forwardTo = await MainActor.run {
            HomeVaultLogic.forwardServer(phoneMirrors: mirrors,
                                         ownerServerList: nostrService.serverLists[nostrService.activeHexPubkey] ?? [])
        }
        #else
        let forwardTo: String? = nil
        #endif
        let servers = VaultOffChoice.uploadServers(mirrors: mirrors, forwardTo: forwardTo)
        guard !servers.isEmpty else {
            appLog("post upload stopped: the vault is off and no outside media server is set up; the file stays in the post", level: "ERROR")
            return .vaultOff(noServer: true)
        }
        // An earlier attachment found every server down just now.
        guard !skipOutsideServers else { return .vaultOff(noServer: false) }
        BlossomRefusals.shared.clear(sha256: sha256)
        if let url = await firstHostingMirror(source: source, sha256: sha256, contentType: contentType, mirrors: servers,
                                              authBase64: authBase64, use: use, progress: progress) {
            appLog("post upload ok with the vault off — \(url.absoluteString)")
            await noteFileUploaded(sha256: sha256, contentType: contentType, size: source.byteCount,
                                   servers: HomeVaultLogic.fileNoteServers(configured: servers, hosted: url))
            return .hosted(url)
        }
        guard !PublicMediaLink.publicServers(servers).isEmpty else {
            appLog("post upload stopped: the vault is off and every media server is on the home network", level: "ERROR")
            return .homeServersOnly
        }
        appLog("post upload stopped: the vault is off and no media server took \(sha256.prefix(8)); the file stays in the post", level: "WARN")
        return .vaultOff(noServer: false)
    }
}
