import Foundation

/// What holds still while the device saves power: everything that moves by
/// itself, whoever is looking. What a finger moves still moves.
/// `PowerSaveMode` says when that is.
enum PowerSaveRule {
    /// The system's Low Power Mode. The one place to add another reason.
    static func saves(lowPowerMode: Bool) -> Bool { lowPowerMode }

    /// A GIF that would play shows its first frame.
    static func playsGIF(wanted: Bool, saving: Bool) -> Bool { wanted && !saving }

    /// The Web of Trust globe turns only under a finger (`GlobeCamera.drifts`).
    static func globeDrifts(saving: Bool) -> Bool { !saving }
}
