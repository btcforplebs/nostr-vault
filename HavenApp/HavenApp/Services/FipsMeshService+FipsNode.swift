#if os(iOS)
import Foundation
import UIKit

/// The engine's side of the FIPS Node switch (FipsNodeSwitch). While FIPS
/// Node runs, NV's engine stays off except for the owner's kiosk, which
/// carries strangers: FIPS Node lets only the owner's own devices in.
extension FipsMeshService {
    /// FIPS Node took over: stop every engine use but the owner's kiosk, and
    /// with it the relay's mesh door (stopEngine sends SetMeshServingC(0)).
    func fipsNodeTookOver() {
        let ownerKiosk = (kioskActive || starting) && !isTemporaryShare
            && UserDefaults.standard.bool(forKey: Self.kioskWantedKey)
        guard !ownerKiosk else {
            print("FipsMesh: FIPS Node running, kiosk mode keeps the engine for strangers")
            return
        }
        // A copy window or sharing while open: FIPS Node's fd listener
        // serves the owner's devices now.
        if isTemporaryShare { stopKiosk() }
        dropClientEngine()
        // A dial or push may have an engine up before clientActive is set.
        stopEngine()
    }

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
