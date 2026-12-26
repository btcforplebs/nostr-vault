import Foundation

/// What each relay said to one send of an event, over all its tries: whether
/// one may hold it although none said yes (UnsentList). A clear no counts
/// only from a relay that never left a try unanswered.
struct RelayAnswers {
    enum Heard {
        /// The relays it goes to.
        case asked([String])
        /// The broadcaster's own words for no answer are "timeout" (it was
        /// sent) and "connection failed" (the relay was never reached).
        case answer(relay: String, success: Bool, message: String)
    }

    /// Nil until the relays are known.
    private(set) var asked: Set<String>?
    private var silent: Set<String> = []
    private var refusing: Set<String> = []
    private var unreached: Set<String> = []

    mutating func hear(_ heard: Heard) {
        switch heard {
        case .asked(let relays):
            asked = (asked ?? []).union(relays.map(ProfileReach.key))
        case .answer(let relay, let success, let message):
            let relay = ProfileReach.key(relay)
            // "duplicate:" is a no from a relay that has it.
            if success || message == "timeout" || message.lowercased().hasPrefix("duplicate:") {
                silent.insert(relay)
            } else if message == "connection failed" {
                unreached.insert(relay)
            } else {
                refusing.insert(relay)
            }
        }
    }

    /// Relays that said no each time they were reached.
    var saidNo: Set<String> { refusing.subtracting(silent) }
    /// Relays it never got to.
    var neverReached: Set<String> { unreached.subtracting(silent).subtracting(refusing) }
    /// Relays that may hold it: no answer to one try, or not heard from yet.
    var mayHaveIt: Set<String> { silent.union((asked ?? []).subtracting(refusing).subtracting(unreached)) }
}
