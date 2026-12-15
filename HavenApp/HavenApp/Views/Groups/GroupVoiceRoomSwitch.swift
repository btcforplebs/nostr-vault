import SwiftUI

/// "Voice room" on/off for a group's admins (group audio G3), in group
/// info. Every admin sees it. It can be turned on only when the group's
/// relay hosts rooms (204 at `/.well-known/nip29/livekit`); otherwise it
/// says why (the relay's answer, or no answer) with Check again, instead of
/// hiding. The switch follows the relay's 39000: it moves once the relay
/// took the edit and sent the group's details again.
/// Android twin (G4): ui/screens/groups/GroupVoiceRoomSwitch.kt.
struct GroupVoiceRoomSwitch: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    /// The relay's probe answer, nil while asking.
    @State private var probe: GroupVoice.ProbeAnswer?
    @State private var checks = 0
    @State private var saving = false
    @State private var failure: String?

    private var isOn: Bool { groups.voiceSupport(ref)?.hasRoom == true }
    /// Turning it off always works; turning it on needs a relay that hosts rooms.
    private var canChange: Bool { isOn || probe == .rooms }

    var body: some View {
        Group {
            if groups.isAdmin(ref) {
                Section {
                    Toggle(isOn: Binding(get: { isOn }, set: save)) {
                        HStack(spacing: 8) {
                            Text("Voice room")
                            if saving || probe == nil { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(saving || !canChange || !groups.canSign || groups.voiceSupport(ref) == nil)
                    if !isOn, let reason = probe?.reason {
                        Text(reason).foregroundColor(.secondary).font(.appSystem(size: 13))
                        Button("Check again") { checks += 1 }
                    }
                    if let failure {
                        Text(failure).foregroundColor(.red).font(.appSystem(size: 13))
                    }
                } footer: {
                    Text("Members can talk in the group's own room. The relay runs it, and its server can hear the audio.")
                }
            }
        }
        .task(id: ProbeRun(ref: ref, checks: checks)) {
            probe = nil
            probe = await GroupVoiceToken.probe(ref, fresh: checks > 0)
        }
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

/// One probe run: a new group, or Check again.
private struct ProbeRun: Hashable {
    let ref: GroupRef
    let checks: Int
}
