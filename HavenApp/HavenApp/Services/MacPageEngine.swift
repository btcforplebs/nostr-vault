#if os(macOS)
import Foundation

/// The Mac's mesh engine while it runs only to read `.fips` pages: the Mesh
/// switch is on, no device is listed under My Devices, and a browser window
/// is open. It shares nothing: no `NvFipsExport`, and Haven's mesh door stays
/// shut (`SetMeshServingC` is never opened here). `MacFipsMeshService` starts
/// and stops it; to everything else the mesh is not running.
enum MacPageEngine {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var up = false

    /// The running engine is this one. Set right before it starts and cleared
    /// once it has stopped, in the order the service queues them, so nothing
    /// sees it running unmarked. Read off the main thread too (`LiveNearbyEngine`).
    static var isUp: Bool {
        get { lock.withLock { up } }
        set { lock.withLock { up = newValue } }
    }

    /// Off the main thread: a start can take seconds.
    static func start(nsec: String?, options: String) -> Bool {
        guard let nsec else { return false }
        SetMeshServingC(0)
        isUp = true
        let rc = NvFipsStart(nsec, options)
        if rc != 0 {
            isUp = false
            MeshDiagnostics.log("mesh for .fips pages did not start (\(rc))")
        }
        return rc == 0
    }
}
#endif
