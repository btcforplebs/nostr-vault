import Foundation

/// A relay message the profile acts on, parsed off the main thread.
enum ProfileRelayMessage {
    /// `subId`: which REQ it answers, so a page can tell its own posts
    /// from the opening subscription's.
    case event(NostrEvent, subId: String)
    /// EOSE or CLOSED. CLOSED counts the same as EOSE: the relay is saying it
    /// will send nothing more under this subscription. A refusal (sub cap,
    /// rate limit) reads identically to an exhausted history from here, and
    /// ignoring it left the page hanging on a relay that was never going to
    /// answer.
    /// `refused` is true for CLOSED.
    case done(subId: String, refused: Bool)

    /// One decode straight from the text. Going through JSONSerialization,
    /// back to data and then JSONDecoder read every event three times.
    init?(_ message: String) {
        guard let frame = try? JSONDecoder().decode(Frame.self, from: Data(message.utf8)),
              let parsed = frame.message else { return nil }
        self = parsed
    }

    /// `["EVENT", subId, event]`, `["EOSE", subId]` or `["CLOSED", subId, reason]`.
    private struct Frame: Decodable {
        let message: ProfileRelayMessage?

        init(from decoder: Decoder) throws {
            var items = try decoder.unkeyedContainer()
            switch try items.decode(String.self) {
            case "EVENT":
                let subId = try items.decode(String.self)
                message = .event(try items.decode(NostrEvent.self), subId: subId)
            case let kind where kind == "EOSE" || kind == "CLOSED":
                message = .done(subId: items.isAtEnd ? "" : (try? items.decode(String.self)) ?? "",
                                refused: kind == "CLOSED")
            default:
                message = nil
            }
        }
    }
}
