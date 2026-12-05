import SwiftUI

struct RevealKeySheetView: View {
    @Environment(\.dismiss) private var dismiss
    var onDismiss: (() -> Void)? = nil
    @ObservedObject var configService: ConfigService
    let npub: String

    @State private var password = ""
    @State private var revealedNsec: String? = nil
    /// The ncryptsec this device keeps for the account, handed over as it is
    /// (LockedKeyExport.kept); nil for an old plaintext key, which the user
    /// locks with a new password instead (Tron, PR 1658).
    @State private var keptLockedKey: String? = nil
    @State private var errorMessage: String? = nil
    @State private var copied = false

    // The key shows only for a typed password (RevealKeyGate): no fallback to
    // the password saved on this device, so the passcode alone never reveals.
    var body: some View {
        sheetContent
    }

    @ViewBuilder
    private var sheetContent: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") {
                    performDismiss()
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Text("Reveal Private Key")
                    .font(.appHeadline)

                Spacer()

                if revealedNsec == nil {
                    Button("Unlock") {
                        decryptKey()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.havenPurple)
                    .disabled(password.isEmpty)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") {
                        performDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.havenPurple)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
            .background(Color.platformControlBackground.opacity(0.5))

            VStack(alignment: .leading, spacing: 16) {
                if let nsec = revealedNsec {
                    revealedKeyContent(nsec: nsec)
                } else {
                    passwordEntryContent()
                }
            }
            .padding(20)

            Spacer()
        }
        .background(Color.platformSecondaryGroupedBackground)
        .frame(width: 480, height: revealedNsec != nil ? 460 : 220)
        #else
        NavigationStack {
            Form {
                if let nsec = revealedNsec {
                    Section("Private Key") {
                        revealedKeyContent(nsec: nsec)
                    }
                } else {
                    Section {
                        SecureField("NIP-49 Password", text: $password)
                            .textContentType(.password)
                            .onSubmit { decryptKey() }
                    } header: {
                        Text("Enter Password")
                    }
                    if let error = errorMessage {
                        Text(error).foregroundColor(.red).font(.appCaption)
                    }
                }
            }
            .warmFormBackground()
            .navigationTitle("Reveal Private Key")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { performDismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if revealedNsec == nil {
                        Button("Unlock") { decryptKey() }
                            .disabled(password.isEmpty)
                    } else {
                        Button("Done") { performDismiss() }
                    }
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func passwordEntryContent() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter Password")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)

            SecureField("NIP-49 Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
                .font(.appBody)
                .onSubmit { decryptKey() }
        }

        if let error = errorMessage {
            Text(error)
                .foregroundColor(.red)
                .font(.appCaption)
        }
    }

    @ViewBuilder
    private func revealedKeyContent(nsec: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your Private Key (nsec)")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.secondary)

            Text(nsec)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.platformControlBackground)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.gray.opacity(0.2), lineWidth: 1)
                )
                .keySnapshotCover()

            Button {
                copyNsec(nsec)
            } label: {
                Label(
                    copied ? "Copied!" : "Copy to Clipboard",
                    systemImage: copied ? "checkmark" : "doc.on.doc"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Text("Keep this key safe. Anyone with your nsec has full control of your Nostr identity.")
                .font(.appCaption2)
                .foregroundColor(.orange)

            LockedKeyCopyButton(kept: keptLockedKey, nsec: nsec)
        }
    }


    private func decryptKey() {
        guard let password = RevealKeyGate.password(typed: password) else { return }
        errorMessage = nil

        let isOwner = (npub == configService.config.ownerNpub)

        do {
            let nsec: String
            let stored: String
            if isOwner {
                nsec = try configService.config.getDecryptedNsec(password: password)
                stored = configService.config.ownerNcryptsec
            } else {
                guard let ncryptsec = configService.config.accountCredentials[npub],
                      !ncryptsec.isEmpty else {
                    errorMessage = "No encrypted key found for this account"
                    return
                }
                nsec = try NIP49Service.decrypt(ncryptsec: ncryptsec, password: password)
                stored = ncryptsec
            }
            revealedNsec = nsec
            // Never lock with the reveal field: a plaintext owner key reveals for
            // any password, so it was never checked (Tron, PR 1658).
            // A key kept in an older layout is re-sealed in the standard one,
            // so the copy opens in other apps (Tron, PR 3112).
            keptLockedKey = LockedKeyExport.forCopy(stored) {
                let fresh = try NIP49Service.encrypt(nsec: nsec, password: password)
                guard try NIP49Service.decrypt(ncryptsec: fresh, password: password) == nsec else {
                    throw NIP49Service.NIP49Error.encodingFailed
                }
                return fresh
            }
        } catch {
            errorMessage = "Incorrect password or decryption failed"
        }
    }

    private func copyNsec(_ nsec: String) {
        PlatformClipboard.copySecret(nsec)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run { copied = false }
        }
    }

    private func performDismiss() {
        revealedNsec = nil
        keptLockedKey = nil
        password = ""
        errorMessage = nil

        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}
