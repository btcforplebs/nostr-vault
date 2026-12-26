import SwiftUI

/// Settings › Accounts › Add Account. Takes everything sign-in takes, with
/// the same field and rules (`NostrKeyFields`, `NostrKeyEntry`), and adds it
/// beside the current account (`AccountAdder`).
struct AddAccountSheetView: View {
    @Environment(\.dismiss) private var dismiss
    var onDismiss: (() -> Void)? = nil
    @ObservedObject var configService: ConfigService

    @State private var entry = NostrKeyEntry(action: .addAccount)
    @State private var errorText: String?
    @State private var isWorking = false
    /// A signer button is connecting. It shows its own progress and Cancel.
    @State private var isPairing = false
    @State private var attempt = Attempt()
    @State private var addTask: Task<Void, Never>?

    /// One try. Cancelled once the sheet is gone: an answer that comes later
    /// adds nothing.
    private final class Attempt { var cancelled = false }

    private var adder: AccountAdder { AccountAdder(store: configService, signer: AccountAddSignerLogin.shared) }
    private var canAdd: Bool { entry.canContinue && !isWorking && !isPairing }

    var body: some View {
        content
            .onChange(of: entry.text) { _, _ in errorText = nil }
            .onDisappear { stop() }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Button("Cancel") { performDismiss() }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text("Add Account").font(.appHeadline)
                Spacer()
                Button("Add") { add() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.havenPurple)
                    .disabled(!canAdd)
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
            .background(Color.platformControlBackground.opacity(0.5))
            ScrollView { fields.padding(20) }
        }
        .background(Color.platformSecondaryGroupedBackground)
        .frame(width: 480, height: 480)
        #else
        NavigationStack {
            ScrollView { fields.padding(20) }
                .warmFormBackground()
                .navigationTitle("Add Account")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { performDismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Add") { add() }.disabled(!canAdd) }
                }
        }
        #endif
    }

    private var fields: some View {
        VStack(spacing: 20) {
            Text("Paste a public key or name@domain to read. Add a private key or signer app to post too.")
                .font(.appSystem(size: 15))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            NostrKeyFields(
                entry: $entry,
                colors: .settings,
                showsSignerButtons: true,
                onSubmit: { if canAdd { add() } },
                onPaired: { try await pair($0, signerPubkey: $1) }
            )
            // Locked while a typed one is added; the sheet's Cancel stops it.
            .disabled(isWorking)

            if isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(entry.kind.canPost ? "Connecting. Approve it in your signer app if it asks." : "Checking…")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                }
            }

            if isWorking || isPairing {
                SignerWakingNote(font: .appCaption)
            }

            if let errorText {
                Text(errorText)
                    .font(.appSystem(size: 13))
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Your private key stays on this device. It's never sent anywhere.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .movesWithSignerWakingNote(waiting: isWorking || isPairing)
    }

    // MARK: - Adding

    private func add() {
        let attempt = beginAttempt()
        isWorking = true
        addTask = Task {
            defer { isWorking = false }
            do {
                switch try entry.resolve() {
                case .readOnly(let npub):
                    try adder.addReadOnly(npub: npub)
                case .lookUp(let name):
                    let npub = try await NIP05Lookup.npub(for: name)
                    if attempt.cancelled { return }
                    try adder.addReadOnly(npub: npub)
                case .key(let npub, let nsec, let password):
                    try adder.addKey(npub: npub, nsec: nsec, password: password)
                case .signer(let link):
                    try await adder.addSigner(link: link, isCancelled: { attempt.cancelled })
                case nil:
                    return
                }
                performDismiss()
            } catch is CancellationError {
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    /// Meshign or Clave approved: the link and client key they paired. An
    /// error shows under the button that was used.
    private func pair(_ request: NIP46Service.NostrConnectRequest, signerPubkey: String) async throws {
        let attempt = beginAttempt()
        isPairing = true
        // A cancelled one may end after the next has begun.
        defer { if self.attempt === attempt { isPairing = false } }
        try await adder.addSigner(
            link: NIP46Service.bunkerURI(for: request, signerPubkey: signerPubkey),
            clientKey: (request.clientSecretKey, request.clientPubkey),
            isCancelled: { attempt.cancelled || Task.isCancelled })
        performDismiss()
    }

    /// One at a time: a new try cancels the one still running.
    private func beginAttempt() -> Attempt {
        attempt.cancelled = true
        addTask?.cancel()
        let new = Attempt()
        attempt = new
        errorText = nil
        return new
    }

    private func stop() {
        attempt.cancelled = true
        addTask?.cancel()
        // An approval still open in Meshign has no one left to take it.
        MeshignSignIn.shared.cancel()
    }

    private func performDismiss() {
        stop()
        if let onDismiss = onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }
}

private extension NostrKeyFieldColors {
    /// The app's own colours, light or dark.
    @MainActor static var settings: NostrKeyFieldColors {
        NostrKeyFieldColors(
            textPrimary: .primary, textSecondary: .secondary, textMuted: .secondary,
            bgCard: .platformControlBackground, bgElevated: .platformControlBackground,
            borderSubtle: Color.gray.opacity(0.35), borderActive: .havenPurple,
            accentPrimary: .accentText, success: .havenOnline, error: .red)
    }
}
