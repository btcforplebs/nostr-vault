import SwiftUI

/// "Sign in with Meshign" on this phone (spec §1.1): opens Meshign with this
/// app's new NIP-46 client key; Meshign pre-binds it and comes back with its
/// FIPS bunker link, which `onPaired` stores and connects through FIPS Node.
/// While it waits or can't connect, the pill says why (§1.5).
struct SignInWithMeshignView: View {
    /// Same hand-off as Sign in with Clave: the request carries the link.
    let onPaired: (NIP46Service.NostrConnectRequest, String) async throws -> Void

    @ObservedObject private var signIn = MeshignSignIn.shared
    @State private var waiting = false
    @State private var connecting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !waiting {
                Button { start() } label: {
                    Label("Sign in with Meshign", systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("signInWithMeshign")
                Text("Opens Meshign. Allow there and you'll come straight back. Signs over the FIPS mesh, never a relay.")
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(connecting ? "Connecting to Meshign through FIPS Node…" : "Allow Nostr Vault in Meshign, then come back here.")
                        .font(.appCaption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Cancel", role: .cancel) { cancel() }
                        .buttonStyle(.borderless)
                }
            }
            if errorMessage != nil || connecting {
                FipsSignerPill { retry() }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.appCaption)
                    .foregroundColor(.secondary)
            }
        }
        .onReceive(signIn.$answer) { answer in
            guard let answer else { return }
            finish(link: answer.link, pending: answer.pending)
        }
        .onReceive(NotificationCenter.default.publisher(for: .fipsNodePaired)) { _ in retry() }
    }

    @State private var lastLink: (String, MeshignSignIn.Pending)?

    private func start() {
        errorMessage = nil
        FipsNodePairing.shared.pairMessage = nil
        guard let url = signIn.start() else {
            errorMessage = String(localized: "Couldn't create a sign-in request. Try again.")
            return
        }
        waiting = true
        PlatformURL.open(url)
    }

    private func cancel() {
        signIn.cancel()
        waiting = false
        connecting = false
    }

    private func retry() {
        guard let (link, pending) = lastLink, !connecting else { return }
        finish(link: link, pending: pending)
    }

    private func finish(link: String, pending: MeshignSignIn.Pending) {
        lastLink = (link, pending)
        connecting = true
        waiting = true
        errorMessage = nil
        FipsNodePairing.shared.show(.connecting)
        guard let signer = BunkerURI.parse(link)?.signerPubkey else { return }
        let request = NIP46Service.NostrConnectRequest(
            uri: link, clientSecretKey: pending.clientSecretKey, clientPubkey: pending.clientPubkey,
            secret: "", relays: [], startedAt: Int(pending.started.timeIntervalSince1970) - 5, bunkerLink: link)
        Task {
            do {
                try await onPaired(request, signer)
                lastLink = nil
                waiting = false
            } catch {
                errorMessage = error.localizedDescription
                waiting = false
            }
            connecting = false
        }
    }
}
