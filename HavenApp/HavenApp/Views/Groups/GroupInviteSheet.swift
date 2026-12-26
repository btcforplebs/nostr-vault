import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A new invite code the relay took (9009): the code, Copy, and Share with
/// the link, address and code in Android's shape (`GroupAdmin.inviteText`).
/// Also "Invite a friend" (`relayCode`, a NIP-43 invite, `rc` in the link):
/// no code to read out, just the link to share, good for 3 days.
/// Android twin: ui/screens/groups/GroupInviteSheet.kt.
struct GroupInviteSheet: View {
    let ref: GroupRef
    let name: String
    /// The group's own invite code (9009); nil for Invite a friend.
    var code: String?
    /// The relay invite (28935 `claim`) in the link as `rc`.
    var relayCode: String?
    /// When `relayCode` stops working (unix seconds).
    var expiresAt: Int?
    @ObservedObject private var groups = GroupService.shared
    @Environment(\.dismiss) private var dismiss

    private var text: String {
        GroupAdmin.inviteText(name: name, ref: ref, code: code, relayKey: groups.relayKeyHex(ref), relayCode: relayCode)
    }

    private var isClosed: Bool { groups.states[ref]?.info?.isClosed == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let code {
                        Text(code)
                            .font(.appSystem(size: 28, weight: .semibold).monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .accessibilityLabel("Invite code \(code.map(String.init).joined(separator: " "))")
                    } else {
                        Label {
                            Text("Invite to \(name)").font(.appSystem(size: 17, weight: .semibold))
                        } icon: {
                            Image(systemName: "person.badge.plus")
                        }
                        .padding(.vertical, 4)
                    }
                    Text(ref.canonicalId)
                        .font(.appSystem(size: 13).monospaced())
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                } footer: {
                    Text(footer)
                }
                Section {
                    ShareLink(item: text) { Label("Share invite", systemImage: "square.and.arrow.up") }
                    Button(action: copy) { Label("Copy invite", systemImage: "doc.on.doc") }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(code == nil ? "Invite a friend" : "Invite code")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var footer: String {
        guard relayCode != nil else {
            return "Send both to the person you're inviting. They paste the address and the code in Join a group."
        }
        var lines = ["Send the link to one person. It works once and expires \(Self.expiry(expiresAt))."]
        if code == nil, isClosed {
            lines.append("This group is invite only, so an admin still has to let them in after they ask to join.")
        }
        return lines.joined(separator: " ")
    }

    /// "in 3 days", "in 5 hours", or "soon".
    static func expiry(_ at: Int?, now: Date = Date()) -> String {
        guard let at else { return "in 3 days" }
        let left = TimeInterval(at) - now.timeIntervalSince1970
        let days = Int((left / 86_400).rounded())
        if days >= 1 { return days == 1 ? "in 1 day" : "in \(days) days" }
        let hours = Int(left / 3_600)
        return hours >= 1 ? (hours == 1 ? "in 1 hour" : "in \(hours) hours") : "soon"
    }

    private func copy() {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
