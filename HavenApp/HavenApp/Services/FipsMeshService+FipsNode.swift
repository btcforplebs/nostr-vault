#if os(iOS)
import Foundation
import UIKit

/// The engine's side of the FIPS Node switch (FipsNodeSwitch). While FIPS
/// Node runs, NV's engine stays off, kiosk mode too (FIPS way only): FIPS
/// Node's fd door serves the owner's devices and the capped strangers'
/// door (FipsNodeListen). Two nodes on one phone cycled NV's on every
/// trip out (Tron, MESHIGN_FIRST_DEVICE_RUN_LOGS bug 3).
extension FipsMeshService {
    /// FIPS Node took over: stop every engine use, and with it the relay's
    /// mesh door (stopEngine sends SetMeshServingC(0)). The owner's kiosk
    /// stays wanted, so it comes back when FIPS Node stops (fipsNodeLeft).
    func fipsNodeTookOver() {
        if kioskActive || starting {
            print("FipsMesh: FIPS Node running, kiosk mode paused until it stops")
            // leavingApp keeps the owner's wish; a copy window just ends.
            stopKiosk(leavingApp: true, notify: false)
        }
        dropClientEngine()
        // A dial or push may have an engine up before clientActive is set.
        stopEngine()
    }

    /// Kiosk mode asked for while FIPS Node runs: kept wanted, not started.
    /// True when it held the start.
    func holdKioskForFipsNode() -> Bool {
        guard FipsNodePath.isActive else { return false }
        if !isTemporaryShare { UserDefaults.standard.set(true, forKey: Self.kioskWantedKey) }
        return true
    }

    static let fipsNodeHoldsMessage = "FIPS Node is sharing this phone on the mesh now. Mobile vault mode comes back when FIPS Node stops."

    /// FIPS Node's fd door spent today's strangers budget (FipsNodeListen).
    /// The kiosk engine keeps the limit it started with, so the owner's
    /// kiosk starts a new session: it takes today's spent budget and pauses
    /// strangers until tomorrow. My Devices keep full access.
    func fdDoorSpentBudget() {
        guard kioskActive, pausedUntil == nil else { return }
        shareAgain()
    }

    /// FIPS Node stopped: start again what the engine did before.
    func fipsNodeLeft() {
        guard UIApplication.shared.applicationState == .active, !kioskActive, !starting else { return }
        if UserDefaults.standard.bool(forKey: Self.kioskWantedKey) {
            startKiosk()
        } else {
            shareWhileOpenIfWanted()
        }
    }
}
#endif
