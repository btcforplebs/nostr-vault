import Foundation

/// A group's voice room as the group's relay states it (group audio G3):
/// whether it has one (`livekit` in its 39000) and who is in it (39004),
/// and an admin turning it on or off (kind 9002). Joining the room itself
/// is `GroupVoiceService`. Android twin (G4): service/groups/GroupService+Voice.kt.
extension GroupService {
    /// The group's room, nil until its 39000 came in.
    func voiceSupport(_ ref: GroupRef) -> GroupVoiceSupport? { states[ref]?.voice }

    /// Who the relay says is in the room (39004), empty when none came in.
    func voiceParticipants(_ ref: GroupRef) -> [String] { states[ref]?.voiceParticipants ?? [] }

    /// The account is one of the group's admins (its 39001).
    func isAdmin(_ ref: GroupRef) -> Bool {
        states[ref]?.admins?.contains { $0.pubkey == account } == true
    }

    /// The relay-signed 39000 and 39004 of `ref`, after `GroupRouting` took them.
    func receiveVoice(_ event: GroupWireEvent, ref: GroupRef, relayKey: GroupRouting.RelayKey) {
        switch event.kind {
        case GroupKinds.metadata:
            guard let support = GroupVoice.support(from: event, ref: ref, relayKey: relayKey) else { return }
            states[ref]?.voice = support
            states[ref]?.metadataTags = event.tags
        case GroupKinds.livekitParticipants:
            if let list = GroupVoice.participants(from: event, ref: ref, relayKey: relayKey) {
                states[ref]?.voiceParticipants = list
            }
        default:
            break
        }
    }

    /// Turns the group's voice room on or off with a 9002 that carries the
    /// rest of its current 39000 unchanged (`GroupVoiceEdit`). nil when the
    /// relay took it; otherwise why not. The switch shows the new state once
    /// the relay's next 39000 says so.
    func setVoiceRoom(_ ref: GroupRef, on: Bool) async -> String? {
        guard canSign else { return Self.readOnly }
        guard let current = states[ref]?.metadataTags,
              let tags = GroupVoiceEdit.tags(current: current, ref: ref, on: on) else {
            return "The group's details haven't loaded yet."
        }
        switch await publishAction(kind: GroupVoiceEdit.editMetadataKind, tags: tags, ref: ref) {
        case .sent: return nil
        case .failed(let why): return why
        default: return Self.notSigned
        }
    }
}
