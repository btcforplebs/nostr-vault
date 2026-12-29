import Foundation

/// "Add a device" turns the mesh on so the two devices can reach each other.
/// Closing it with nothing linked puts the switch back where it was.
struct MeshForPairing: Equatable {
    private var turnedOn = false
    private var linked = false

    /// Add a device opens. True when the mesh has to be turned on for it.
    mutating func opens(meshOn: Bool) -> Bool {
        turnedOn = !meshOn
        linked = false
        return turnedOn
    }

    /// A device was added, or turned out to be linked already: the mesh stays.
    mutating func didLink() { linked = true }

    /// Add a device closed. True when the mesh has to be turned off again.
    mutating func closes(meshOn: Bool) -> Bool {
        defer { turnedOn = false }
        return turnedOn && !linked && meshOn
    }
}
