import SwiftUI

/// The identity field and everything under it that explains or completes what
/// was typed: the scan button, the one-line meaning, the password, and the
/// signer app buttons. The rules are `NostrKeyEntry`'s. Shared by sign-in
/// (`UseNostrKeyStep`) and Settings › Add Account.
struct NostrKeyFields: View {
    @Binding var entry: NostrKeyEntry
    /// A signer app is already connected (sign-in, after pairing).
    var signerConnected = false
    var colors: NostrKeyFieldColors = .wizard
    /// The signer app buttons are open from the start, not behind one button.
    var showsSignerButtons = false
    /// Return on the keyboard: the caller checks it can go on.
    let onSubmit: () -> Void
    /// A signer app answered: store and connect it; throws to show an error.
    let onPaired: (NIP46Service.NostrConnectRequest, String) async throws -> Void

    @State private var showingScanner = false
    @State private var showingSigner = false

    var body: some View {
        VStack(spacing: 20) {
            keyField

            if let line = modeLine {
                modeCard(line)
            }

            if entry.needsPassword {
                passwordField
            }

            if signerConnected == false && !entry.kind.canPost {
                signerSection
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showingScanner) {
            QRScannerView(title: "Scan your key or signer link") { code in
                showingScanner = false
                entry.text = code
            }
        }
        #endif
    }

    private var modeLine: NostrKeyEntry.ModeLine? {
        if signerConnected {
            return NostrKeyEntry.ModeLine(tone: .post, title: "Signer connected · you can post",
                                          detail: "Your signer app approves each post. Your key never touches Nostr Vault.")
        }
        return entry.modeLine
    }

    private var isUsable: Bool { signerConnected || entry.isUsable }

    // MARK: Field

    private var keyField: some View {
        HStack(spacing: 8) {
            TextField("npub, name@domain, nsec or bunker://", text: $entry.text)
                .textFieldStyle(.plain)
                .font(.appSystem(size: 15, design: .monospaced))
                .foregroundColor(colors.textPrimary)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                #endif
                .accessibilityLabel("Your key or name")
                // The keyboard covers Continue on a phone; Return does the same.
                .submitLabel(.continue)
                .onSubmit { onSubmit() }
                // A pasted nsec must not show in the app switcher.
                .keySnapshotCover()
            #if os(iOS)
            Button { showingScanner = true } label: {
                Image(systemName: "qrcode.viewfinder")
                    .font(.appSystem(size: 20))
                    .foregroundColor(colors.accentPrimary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scan a QR code")
            #endif
        }
        .padding(14)
        .background(colors.bgCard)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isUsable ? colors.borderActive : colors.borderSubtle, lineWidth: isUsable ? 2 : 1)
        )
    }

    private func modeCard(_ line: NostrKeyEntry.ModeLine) -> some View {
        let color: Color = switch line.tone {
        case .read: colors.textSecondary
        case .post: colors.success
        case .error: colors.error
        }
        let icon = switch line.tone {
        case .read: "eye"
        case .post: "checkmark.circle.fill"
        case .error: "exclamationmark.circle"
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundColor(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(line.title)
                    .font(.appSystem(size: 14, weight: .semibold))
                    .foregroundColor(colors.textPrimary)
                Text(line.detail)
                    .font(.appSystem(size: 13))
                    .foregroundColor(colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(colors.bgCard)
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    // MARK: Password

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.isEncrypted
                 ? "Password for this key"
                 : "Choose a password to lock your key on this device")
                .font(.appSystem(size: 13))
                .foregroundColor(colors.textSecondary)
            if !entry.isEncrypted {
                Text("This password locks your secret key. It stays on this device only and is never sent to us or any server. We cannot recover or reset it. If you forget it, your secret key is your only way back in, so keep a copy somewhere safe.")
                    .font(.appSystem(size: 12))
                    .foregroundColor(colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SecureField("Password", text: $entry.password)
                .submitLabel(.continue)
                .onSubmit { onSubmit() }
                .textFieldStyle(.plain)
                .foregroundColor(colors.textPrimary)
                .padding(12)
                .background(colors.bgCard)
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(colors.borderSubtle, lineWidth: 1))
        }
    }

    // MARK: Signer

    @ViewBuilder
    private var signerSection: some View {
        if showingSigner || showsSignerButtons {
            VStack(spacing: 8) {
                SignInWithClaveView(onPaired: onPaired)
                    .tint(colors.accentPrimary)
                Text("Or paste a bunker:// link from any signer app above.")
                    .font(.appSystem(size: 12))
                    .foregroundColor(colors.textMuted)
            }
        } else {
            HStack {
                Rectangle().fill(colors.borderSubtle).frame(height: 1)
                Text("or").font(.appSystem(size: 12)).foregroundColor(colors.textMuted)
                Rectangle().fill(colors.borderSubtle).frame(height: 1)
            }
            Button { showingSigner = true } label: {
                Label("Use a signer app", systemImage: "key.horizontal.fill")
                    .font(.appSystem(size: 15, weight: .semibold))
                    .foregroundColor(colors.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(colors.bgElevated)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
        }
    }
}

/// The colours the fields are drawn in: sign-in's own dark set, or the app's.
struct NostrKeyFieldColors {
    let textPrimary, textSecondary, textMuted, bgCard, bgElevated: Color
    let borderSubtle, borderActive, accentPrimary, success, error: Color

    static let wizard = NostrKeyFieldColors(
        textPrimary: WizardColors.textPrimary, textSecondary: WizardColors.textSecondary,
        textMuted: WizardColors.textMuted, bgCard: WizardColors.bgCard, bgElevated: WizardColors.bgElevated,
        borderSubtle: WizardColors.borderSubtle, borderActive: WizardColors.borderActive,
        accentPrimary: WizardColors.accentPrimary, success: WizardColors.success, error: WizardColors.error)
}
