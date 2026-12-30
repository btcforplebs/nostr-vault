import SwiftUI

/// "Join or add a relay" (groups rebuild A3): paste an `naddr` (kind 39000), a
/// NIP-29 `host'group-id`, a `nostrvault://group` link or a whole invite
/// message (`GroupLink`, which fills in its code), or a relay address with
/// the group id beside it, plus an invite code if the group gave one. The group is added only once
/// its relay has let us in; a refusal shows the relay's own words.
/// Android twin: ui/screens/groups/GroupJoinSheet.kt.
struct GroupJoinSheet: View {
    /// Called with the group once it is joined; the inbox opens its chat.
    var onJoined: (GroupRef) -> Void
    /// A relay's address alone: its chats open in Messages, to look at and join from.
    var onRelay: (String) -> Void
    var onCreate: () -> Void
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var groupId = ""
    @State private var code = ""
    @State private var joining = false
    /// The code the pasted link filled in; another link replaces it.
    @State private var filledCode: String?
    /// The group being joined right now; closing the sheet cancels it.
    @State private var joiningRef: GroupRef?
    @State private var attempt: GroupJoinAttempt?
    @State private var failure: String?
    /// The relay took the request but an admin has to let us in: a Requested row now.
    @State private var requested = false
    /// The pasted link's relay invite was claimed or turned down: the next Join only joins.
    @State private var relayCodeUsed = false

    /// A relay address was typed (not an naddr or host'id): the id goes in its own field.
    private var needsId: Bool {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // `wss://host'id` already names its group.
        return (a.hasPrefix("wss://") || a.hasPrefix("ws://")) && !a.contains("'")
    }

    private var parsedLink: Result<GroupLink, GroupRef.ParseError>? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return nil }
        if needsId {
            guard !groupId.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return GroupRef.make(relay: a, groupId: groupId, allowLoopbackWS: GroupService.allowLoopback).map { GroupLink(ref: $0) }
        }
        return GroupLink.parse(pasted: a, allowLoopbackWS: GroupService.allowLoopback)
    }

    private var parsed: Result<GroupRef, GroupRef.ParseError>? { parsedLink?.map(\.ref) }

    /// The relay typed on its own, with or without wss://.
    private var typedRelay: String? {
        guard groupId.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return GroupRef.relayAlone(address, allowLoopbackWS: GroupService.allowLoopback)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Invite link, naddr1…, host'group-id or wss://relay", text: $address, axis: .vertical)
                        .lineLimit(1...6)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onChange(of: address) { _, _ in
                            relayCodeUsed = false
                            // A pasted invite's code goes in the code field, and leaves with its link.
                            var linkCode: String?
                            if case .success(let link)? = parsedLink { linkCode = link.code }
                            (code, filledCode) = GroupLink.codeField(current: code, filled: filledCode, linkCode: linkCode)
                        }
                    if needsId {
                        TextField("Group id", text: $groupId)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                    }
                    TextField("Invite code (if you have one)", text: $code)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } footer: {
                    if typedRelay != nil {
                        Text("Look at its chats first, or type a group id to join one.")
                    } else if case .failure(let error)? = parsed {
                        Text(Self.explain(error)).foregroundColor(.red)
                    } else if case .success(let ref)? = parsed {
                        Text("Group \(ref.groupId) on \(ref.host)")
                    } else {
                        Text("Groups (NIP-29) live on their own relay. Ask the group for its link or address.")
                    }
                }
                if let typedRelay {
                    Section {
                        Button {
                            dismiss()
                            onRelay(typedRelay)
                        } label: {
                            Label("See this relay's chats", systemImage: "server.rack")
                        }
                    }
                }
                if case .success(let link)? = parsedLink {
                    Section {
                        NavigationLink {
                            GroupPreviewView(link: GroupLink(ref: link.ref, code: code.isEmpty ? link.code : code,
                                                         relayCode: relayCodeUsed ? nil : link.relayCode), embedded: true,
                                             onLeave: { dismiss() })
                        } label: {
                            Label("See the group first", systemImage: "eye")
                        }
                    }
                }
                if requested {
                    Section {
                        Label("Requested · waiting for an admin", systemImage: "clock")
                    } footer: {
                        Text("The group's relay has your request, and it shows under its relay in Messages. Nostr Vault can't approve requests yet, so ask an admin for an invite code.")
                    }
                }
                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.circle.fill")
                            .foregroundColor(.red)
                    } header: {
                        Text("Not joined")
                    }
                }
                if groups.canSign, address.isEmpty {
                    Section {
                        Button {
                            dismiss()
                            onCreate()
                        } label: {
                            Label("Create a group", systemImage: "person.3.fill")
                        }
                    } header: {
                        Text("Start your own")
                    }
                }
                if !groups.canSign {
                    Section { Text(GroupService.readOnly).foregroundColor(.secondary) }
                }
            }
            .formStyle(.grouped)
            .disabled(joining)
            .navigationTitle("Join or add a relay")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onDisappear {
                attempt?.cancel()
                if let ref = joiningRef { groups.cancelJoin(ref) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if joining {
                        ProgressView()
                    } else {
                        Button("Join", action: join)
                            .disabled(!groups.canSign || { if case .success? = parsed { return false } else { return true } }())
                    }
                }
            }
        }
    }

    private func join() {
        guard case .success(let link)? = parsedLink else { return }
        let ref = link.ref
        joining = true
        joiningRef = ref
        failure = nil
        requested = false
        let relayInvite = relayCodeUsed ? nil : link.relayCode
        if relayInvite != nil { relayCodeUsed = true }
        let attempt = GroupJoinAttempt()
        self.attempt = attempt
        Task {
            let outcome = await attempt.run(
                claim: relayInvite.map { rc in { await groups.claimRelayInviteForJoin(ref, code: rc) } },
                join: { await groups.join(ref, code: code) })
            joining = false
            joiningRef = nil
            switch outcome {
            case .cancelled, .answered(.asking), .answered(.requested):
                break
            case .inviteRefused(let why), .answered(.failed(let why)):
                failure = why
            case .answered(.joined):
                dismiss()
                onJoined(ref)
            case .answered(.waiting):
                requested = true
            }
        }
    }

    static func explain(_ error: GroupRef.ParseError) -> String {
        switch error {
        case .notAGroup: return "That isn't a group link or address."
        case .noRelay: return "That link doesn't say which relay the group is on."
        case .badRelay: return "That relay address doesn't look right."
        case .insecureRelay: return "Group relays must use wss:// (encrypted)."
        case .meshRelay: return "Groups can't use a .fips or mesh address."
        case .loopbackRelay: return "That address points at this device."
        case .privateRelay: return "That address is on your local network, not a public relay."
        case .badId: return "Group ids use letters, numbers, - and _."
        }
    }
}
