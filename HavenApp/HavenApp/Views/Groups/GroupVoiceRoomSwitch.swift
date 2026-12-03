import SwiftUI

/// "Voice room" on/off for a group's admins (group audio G3), in group
/// info. Shown only when the group's relay hosts rooms (204 at
/// `/.well-known/nip29/livekit`) and the account is one of the group's
/// admins. The switch follows the relay's 39000: it moves once the relay
/// took the edit and sent the group's details again.
/// Android twin (G4): ui/screens/groups/GroupVoiceRoomSwitch.kt.
struct GroupVoiceRoomSwitch: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @State private var relayHostsRooms = false
    @State private var saving = false
    @State private var failure: String?

    private var isOn: Bool { groups.voiceSupport(ref)?.hasRoom == true }

    var body: some View {
        Group {
            if relayHostsRooms && groups.isAdmin(ref) {
                Section {
                    Toggle(isOn: Binding(get: { isOn }, set: save)) {
                        HStack(spacing: 8) {
                            Text("Voice room")
                            if saving { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(saving || !groups.canSign || groups.voiceSupport(ref) == nil)
                    if let failure {
                        Text(failure).foregroundColor(.red).font(.appSystem(size: 13))
                    }
                } footer: {
                    Text("Members can talk in the group's own room. The relay runs it, and its server can hear the audio.")
                }
            }
        }
        .task(id: ref) { relayHostsRooms = await GroupVoiceService.shared.relaySupportsRooms(ref) }
    }

    private func save(_ on: Bool) {
        guard on != isOn else { return }
        saving = true
        failure = nil
        Task {
            failure = await groups.setVoiceRoom(ref, on: on)
            saving = false
        }
    }
}
