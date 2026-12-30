import Foundation

/// The WoT tab's two sides: your web of trust, and your relays as a river. A
/// button at the tab's top right flips between them, and the dock's button
/// takes the name and icon of the one showing (Logen 2026-12-29).
enum WebSide: String, CaseIterable {
    /// The raw values are saved: never rename one.
    case trust, relays

    /// The side saved on this device; the web of trust when none was.
    static func restored(_ saved: String?) -> WebSide {
        saved.flatMap(WebSide.init(rawValue:)) ?? .trust
    }

    var other: WebSide { self == .trust ? .relays : .trust }

    /// Under the dock's icon.
    var label: String { self == .trust ? "WoT" : "WoR" }

    /// What VoiceOver says.
    var spoken: String { self == .trust ? "Web of trust" : "Web of relays" }
}
