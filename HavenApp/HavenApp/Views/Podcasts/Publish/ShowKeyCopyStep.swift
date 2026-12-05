import SwiftUI

/// "Keep a copy of this show's key" (Tron M2). A show key can't be
/// rebuilt from your nsec, so before the show goes out it must exist
/// somewhere besides this device: read back from a Desktop Vault, or
/// exported as a password-locked ncryptsec. `onSafe` runs once either is
/// done. Without an HTTPS Desktop Vault only export is offered.
struct ShowKeyCopyStep: View {
    let show: String
    let title: String
    let onSafe: () -> Void

    @State private var safety = ShowKeyRules.Safety()
    @State private var saving = false
    @State private var password = ""
    @State private var confirm = ""
    @State private var exportError: String?
    @State private var locked: String?
    @State private var copied = false

    private var owner: String { ConfigService.shared.activeAccountHexPubkey.lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keep a copy of this show's key")
                .font(.appSystem(size: 18, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("Your show has its own key. It can't be rebuilt from your account, so if this device is lost without a copy, the show is gone for good.")
                .font(.appSystem(size: 13))
                .foregroundColor(.secondary)
            Label(safety.line, systemImage: safety.canPublish ? "checkmark.shield" : "exclamationmark.shield")
                .font(.appSystem(size: 13))
            if safety.canReadBack { vaultButton }
            exportBox
        }
        .onAppear {
            safety = ShowKeyRules.Safety(exported: ShowKeyExport.exported(show, owner: owner),
                                         canReadBack: ShowKeyBackup.canReadBack)
            if ShowKeySafetyStore.isSafe(show: show, owner: owner) { onSafe() }
        }
    }

    private var vaultButton: some View {
        Button {
            saving = true
            Task {
                defer { saving = false }
                if let s = try? await ShowKeyBackup.backup(show: show, title: title, owner: owner) {
                    safety = s
                    if ShowKeySafetyStore.isSafe(show: show, owner: owner) { onSafe() }
                } else {
                    safety.readBackFrom = []
                }
            }
        } label: {
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Label("Save to my Desktop Vault", systemImage: "externaldrive.badge.checkmark")
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(saving)
    }

    private var exportBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Export the key").font(.appSystem(size: 15, weight: .semibold))
            Text(ShowKeyRules.exportCaption)
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
            if let locked {
                Text(locked)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(3)
                Button(copied ? "Copied" : "Copy, I'll keep it safe") {
                    PlatformClipboard.copySecret(locked)
                    copied = true
                    ShowKeyExport.markExported(show, owner: owner)
                    safety.exported = true
                    onSafe()
                }
                .buttonStyle(.borderedProminent)
            } else {
                SecureField("Password (8 or more characters)", text: $password).textFieldStyle(.roundedBorder)
                SecureField("Same password again", text: $confirm).textFieldStyle(.roundedBorder)
                if let exportError {
                    Text(exportError).font(.appSystem(size: 12)).foregroundColor(.secondary)
                }
                Button("Lock the key") {
                    switch ShowKeyExport.export(show: show, owner: owner, password: password, confirm: confirm) {
                    case .success(let s): locked = s; password = ""; confirm = ""; exportError = nil
                    case .failure(.password(let why)): exportError = why
                    case .failure(.noKey): exportError = "This show's key isn't on this device for this account."
                    case .failure(.failed): exportError = "Couldn't lock the key. Nothing was made."
                    }
                }
                .disabled(password.isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.08)))
    }
}
