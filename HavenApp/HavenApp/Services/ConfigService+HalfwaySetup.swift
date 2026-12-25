import Foundation

extension ConfigService {
    /// At load: setup left halfway with a saved account that can sign is
    /// finished here, so nobody goes through it again (SetupResume). Publishes
    /// nothing; the caller saves.
    func finishHalfwaySetup() {
        var newKey = SetupNewKey(publicKey: SetupKeyTools.app.publicKey)
        newKey.forgetAtLaunch(config, loadFailed: loadFailed)
        guard let way = SetupResume.way(config, storedKey: {
            SetupStoredOwnerKey.stored(in: config, for: config.ownerNpub,
                                       password: CredentialStore.getOwnerPassword(), tools: .app)
        }) else { return }
        SetupResume.finish(&config, way)
        RelayProcessManager.shared.addLog("Setup was left halfway with a saved account; finished it", level: "INFO")
    }

    /// Where setup keeps the encrypted keys it replaces.
    var setupKeyCopies: SetupKeyCopies {
        SetupKeyCopies(url: relayDataDir.deletingLastPathComponent().appendingPathComponent(SetupKeyCopies.fileName))
    }
}
