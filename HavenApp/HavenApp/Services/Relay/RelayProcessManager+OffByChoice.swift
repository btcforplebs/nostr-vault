import Foundation

extension RelayProcessManager {
    /// The vault is off because its owner wants it off (VaultOffChoice).
    var isOffByChoice: Bool {
        VaultOffChoice.isOff(running: isRunning, booting: isBooting || state == .booting,
                             stoppedByOwner: stoppedByOwner,
                             autoStart: ConfigService.shared.config.autoStartRelay,
                             startedThisSession: startedThisSession)
    }

    /// Stop pressed by the owner: it stays off until they start it.
    func stopByOwner() {
        stoppedByOwner = true
        stopRelay()
    }

    /// Any start, the owner's or an allowed automatic one.
    func noteStarted() {
        stoppedByOwner = false
        startedThisSession = true
    }
}
