import SwiftUI

// "Bring an account": one key field, then the import tour.
// Design: ~/.buzz/OUTBOX/i-use-nostr-mockup.html (Tory, 2026-10-07).

// MARK: - Your key

/// One field for whatever the person already has. What they paste decides
/// the mode (`IdentityInput`): an npub or name@domain is read-only, a private
/// key or a signer app can post.
struct UseNostrKeyStep: View {
    @Binding var npub: String
    @Binding var nsec: String
    @Binding var nsecPassword: String
    @Binding var signingMode: String
    @Binding var signer: SetupSignerPairing.Connected?
    let onContinue: () -> Void

    @State private var entry = NostrKeyEntry()
    @State private var isWorking = false
    @State private var nameLookup = SetupNameLookup()
    @State private var lookingUp = false
    @State private var errorText: String?
    @State private var signerConnected = false
    /// The signer connect running now. Leaving this step cancels it, or it
    /// could sign in after another way in was picked.
    @State private var connecting: Task<Void, Error>?
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer().frame(height: 20)

            Text("Who are you on Nostr?")
                .font(.appSystem(size: isIOSDevice ? 24 : 28, weight: .semibold))
                .foregroundColor(WizardColors.textPrimary)
                .multilineTextAlignment(.center)

            Text("Paste your public key or name@domain to read. Add your private key to post too.")
                .font(.appSystem(size: 15))
                .foregroundColor(WizardColors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            NostrKeyFields(
                entry: $entry,
                signerConnected: signerConnected,
                onSubmit: { if canContinue && !isWorking { handleContinue() } },
                onPaired: { try await pairSigner($0, signerPubkey: $1) }
            )

            if let errorText {
                Text(errorText)
                    .font(.appSystem(size: 13))
                    .foregroundColor(WizardColors.error)
                    .multilineTextAlignment(.center)
            }

            WizardPrimaryButton(
                title: isWorking ? "Checking…" : String(localized: "setup.action.continue"),
                action: handleContinue,
                disabled: !canContinue || isWorking
            )
            if isWorking {
                SignerWakingNote(color: WizardColors.textSecondary, font: .appSystem(size: 12))
            }

            Text("Your private key stays on this device. It's never sent anywhere.")
                .font(.appSystem(size: 12))
                .foregroundColor(WizardColors.textMuted)
                .multilineTextAlignment(.center)
        }
        .opacity(appeared ? 1 : 0)
        .animation(WizardAnimations.fadeIn, value: appeared)
        .onAppear { appeared = true }
        .onChange(of: entry.text) { _, _ in
            errorText = nil
            stopLookUp()
        }
        .onDisappear {
            stopLookUp()
            connecting?.cancel()
            MeshignSignIn.shared.cancel()
        }
    }

    private var canContinue: Bool { signerConnected || entry.canContinue }

    private func handleContinue() {
        if signerConnected { onContinue(); return }
        do {
            switch try entry.resolve() {
            case .readOnly(let found): finishReadOnly(found)
            case .lookUp(let name): lookUp(name)
            case .key(let found, let key, let password):
                npub = found
                nsec = key
                nsecPassword = password
                signingMode = "local"
                onContinue()
            case .signer(let link): connectBunker(link)
            case nil: break
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func finishReadOnly(_ found: String) {
        npub = found
        nsec = ""
        signingMode = "local"
        onContinue()
    }

    // MARK: Network

    private func lookUp(_ name: String) {
        isWorking = true
        lookingUp = true
        nameLookup.start({ try await NIP05Lookup.npub(for: name) }) { result in
            isWorking = false
            lookingUp = false
            switch result {
            case .success(let found): finishReadOnly(found)
            case .failure(let error): errorText = error.localizedDescription
            }
        }
    }

    /// The field changed or the step was left: a late answer must not become
    /// the account.
    private func stopLookUp() {
        nameLookup.cancel()
        if lookingUp { isWorking = false }
        lookingUp = false
    }

    private func connectBunker(_ uri: String) {
        isWorking = true
        // A retry: the last try's error is not this one's.
        errorText = nil
        connecting?.cancel()
        connecting = Task {
            defer { isWorking = false }
            do {
                let info = try NIP46Service.parseBunkerURI(uri)
                let connected = try await SetupSignerPairing.app.pair {
                    $0.nip46SignerPubkey = info.signerPubkey
                    $0.nip46RelayURL = info.relayURL
                    $0.nip46Secret = info.secret
                    $0.nip46BunkerURI = uri
                    $0.setupMode = SetupResume.signerPending
                }
                try adoptSigner(connected)
                onContinue()
            } catch is CancellationError {
            } catch {
                errorText = "Couldn't connect to the signer: \(error.localizedDescription)"
            }
        }
    }

    /// Cancelled, it puts the signer fields back and adopts nothing,
    /// whenever the signer answers.
    private func pairSigner(_ request: NIP46Service.NostrConnectRequest, signerPubkey: String) async throws {
        let uri = NIP46Service.bunkerURI(for: request, signerPubkey: signerPubkey)
        // A name still being looked up must not replace the signer's account.
        stopLookUp()
        // One at a time: a new signer replaces the one still connecting.
        connecting?.cancel()
        let pairing = Task {
            let connected = try await SetupSignerPairing.app.pair {
                $0.nip46SignerPubkey = signerPubkey
                $0.nip46RelayURL = request.relays.first ?? ""
                $0.nip46Secret = ""
                $0.nip46BunkerURI = uri
                $0.nip46ClientSecretKey = request.clientSecretKey
                $0.nip46ClientPubkey = request.clientPubkey
                $0.setupMode = SetupResume.signerPending
            }
            try adoptSigner(connected)
            signerConnected = true
        }
        connecting = pairing
        try await withTaskCancellationHandler { try await pairing.value } onCancel: { pairing.cancel() }
    }

    private func adoptSigner(_ connected: SetupSignerPairing.Connected) throws {
        // One started while the signer was connecting.
        stopLookUp()
        // Without its account, the one typed before would get this signer.
        guard let signerNpub = Bech32.hexToData(connected.pubkey).flatMap({ Bech32.encode(hrp: "npub", data: $0) }) else {
            throw NostrKeyEntry.Problem("The signer answered without an account.")
        }
        npub = signerNpub
        nsec = ""
        signer = connected
        signingMode = "nip46"
    }
}
