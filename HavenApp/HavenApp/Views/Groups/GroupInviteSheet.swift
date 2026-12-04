import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A new invite code the relay took (9009): the code, Copy, and Share with
/// the link, address and code in Android's shape (`GroupAdmin.inviteText`).
/// Android twin: ui/screens/groups/GroupInviteSheet.kt.
struct GroupInviteSheet: View {
    let ref: GroupRef
    let name: String
    let code: String
    @Environment(\.dismiss) private var dismiss

    private var text: String { GroupAdmin.inviteText(name: name, ref: ref, code: code, relayKey: GroupService.shared.relayKeyHex(ref)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(code)
                        .font(.appSystem(size: 28, weight: .semibold).monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .accessibilityLabel("Invite code \(code.map(String.init).joined(separator: " "))")
                    Text(ref.canonicalId)
                        .font(.appSystem(size: 13).monospaced())
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                } footer: {
                    Text("Send both to the person you're inviting. They paste the address and the code in Join a group.")
                }
                Section {
                    ShareLink(item: text) { Label("Share invite", systemImage: "square.and.arrow.up") }
                    Button(action: copy) { Label("Copy invite", systemImage: "doc.on.doc") }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Invite code")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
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
