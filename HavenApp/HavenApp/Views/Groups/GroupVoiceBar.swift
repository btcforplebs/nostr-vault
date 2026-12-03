import SwiftUI

/// The voice room strip at the top of a group chat (group audio G3): who
/// is in the room (faces from the relay's 39004) and Join. Shown only when
/// the group's 39000 has a room. In this room already: Open. A failed
/// join shows its reason here until dismissed.
/// Android twin (G4): ui/screens/groups/GroupVoiceBar.kt.
struct GroupVoiceBar: View {
    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject var nostrService: NostrService
    @Binding var showingRoom: Bool

    private static let maxFaces = 4

    private var people: [String] {
        // In the room: LiveKit knows first; the 39004 can lag a few seconds.
        if voice.session.isIn(ref), voice.session.phase == .live {
            return [groups.account] + voice.session.others
        }
        return groups.voiceParticipants(ref)
    }

    var body: some View {
        if groups.voiceSupport(ref)?.hasRoom == true {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    faces
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Voice room")
                            .font(.appSystem(size: 14, weight: .semibold))
                        Text(subtitle)
                            .font(.appSystem(size: 12))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    action
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                if case .failed(let why) = voice.session.phase, voice.session.ref == ref {
                    HStack(spacing: 8) {
                        Label(why, systemImage: "exclamationmark.triangle.fill")
                            .font(.appSystem(size: 12))
                            .lineLimit(2)
                        Spacer()
                        Button("Dismiss") { voice.dismissFailure() }
                            .font(.appSystem(size: 12, weight: .semibold))
                            .buttonStyle(.plain)
                            .foregroundColor(.accentText)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
                Divider()
            }
            .background(Color.platformSecondaryGroupedBackground)
            .onAppear { nostrService.fetchMissingProfiles(for: people) }
            .onChange(of: people) { _, list in nostrService.fetchMissingProfiles(for: list) }
        }
    }

    private var subtitle: String {
        let count = people.count
        if voice.session.isIn(ref) {
            if voice.session.phase == .joining { return "Joining…" }
            return voice.session.isListenOnly ? "You're listening" : "You're in · \(count) here"
        }
        return count == 0 ? "Nobody here yet" : "\(count) in the room"
    }

    @ViewBuilder
    private var faces: some View {
        let shown = Array(people.prefix(Self.maxFaces))
        if shown.isEmpty {
            Image(systemName: "waveform")
                .font(.appSystem(size: 16, weight: .semibold))
                .foregroundColor(.accentText)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.accentText.opacity(0.12)))
                .accessibilityHidden(true)
        } else {
            HStack(spacing: -8) {
                ForEach(shown, id: \.self) { pubkey in
                    AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 28)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.platformSecondaryGroupedBackground, lineWidth: 2))
                }
                if people.count > Self.maxFaces {
                    Text("+\(people.count - Self.maxFaces)")
                        .font(.appSystem(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.platformWindowBackground))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(people.prefix(Self.maxFaces)
                .map { groups.memberName($0, profiles: nostrService.profiles) }
                .joined(separator: ", "))
        }
    }

    @ViewBuilder
    private var action: some View {
        if voice.session.isIn(ref) {
            if voice.session.phase == .joining {
                ProgressView().controlSize(.small)
            } else {
                Button("Open") { showingRoom = true }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens the voice room")
            }
        } else {
            Button {
                showingRoom = true
                Task { await voice.join(ref) }
            } label: {
                Label("Join", systemImage: "headphones")
            }
            .buttonStyle(.borderedProminent)
            .tint(.havenPurple)
            .disabled(!groups.canSign)
            .accessibilityHint("Joins the group's voice room")
        }
    }
}
