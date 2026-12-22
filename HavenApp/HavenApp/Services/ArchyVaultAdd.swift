import Foundation

/// Adds this device to a vault on an Archy box, saves the vault once its
/// answer checks out, and starts the first copy from it.
@MainActor
enum ArchyVaultAdd {
    /// Nil when it was added, else why not.
    static func add(_ setup: ArchySetup, name: String, config: ConfigService) async -> ArchySetup.Refusal? {
        let why = await setup.add(accounts: config.allAccountNpubs, name: PairDeviceFlow.ownName,
                                  role: PairDeviceFlow.ownRole, steps: .live)
        guard why == nil else {
            // A vault already here keeps its way in.
            if config.config.archyLink(vaultID: setup.link.vaultID) == nil {
                ArchyVaultRoute.shared.release(vaultID: setup.link.vaultID)
            }
            return why
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.editDesktopVaults { $0.setArchyVault(setup.link, name: trimmed) }
        let shown = config.config.archyVaults.first { $0.archy == setup.link }?.displayName ?? trimmed
        Task { await MeshCopyV2Service.shared.start(peer: setup.link.peer, name: shown) }
        return nil
    }
}

private extension ArchySetup.Steps {
    static var live: Self {
        Self(
            deviceHex: {
                await Task.detached {
                    // Asking for the npub makes the key the first time.
                    #if os(iOS)
                    _ = FipsMeshService.meshNpubFromKey()
                    #else
                    _ = MacFipsMeshService.meshNpubFromKey()
                    #endif
                    return MeshKeySigner.secretHex().flatMap(MeshKeySigner.publicHex)
                }.value
            },
            base: { link in await Task.detached { ArchyVaultRoute.shared.base(for: link) }.value },
            sign: { tags, at in
                guard let event = MeshKeySigner.sign(kind: 27235, content: "", tags: tags, createdAt: at),
                      event.created_at == at, let json = try? JSONEncoder().encode(event) else { return nil }
                return (event.id, json.base64EncodedString())
            },
            post: { url, auth, body in
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 25
                request.setValue("Nostr \(auth)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
                let session = URLSession(configuration: .ephemeral)
                defer { session.finishTasksAndInvalidate() }
                guard let (data, response) = try? await session.data(for: request),
                      let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
                return (status, data)
            }
        )
    }
}
