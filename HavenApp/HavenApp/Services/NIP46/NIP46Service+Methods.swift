import Foundation
import Security
#if os(iOS)
import UIKit
#endif

extension NIP46Service {
    // MARK: - NIP-46 Methods

    /// Signs through `signerPubkey`'s session without making it active and
    /// without logging in: the owner's relay AUTH while another bunker account
    /// is active. No live session means an error, not a request to a signer
    /// that cannot sign for that key.
    func signEvent(eventJSON: String, withSigner signerPubkey: String) async throws -> String {
        return try await signerRequest(userAction: Self.isUserAction(eventJSON: eventJSON), queued: Self.waitsInBackgroundQueue(eventJSON: eventJSON)) {
            try await self.callGo { withCStrings([signerPubkey, eventJSON], { p in NIP46SignEventWithC(p[0], p[1]) })}
        }
    }

    func signEvent(eventJSON: String) async throws -> String {
        #if DEBUG
        print("NIP46Service: signEvent called, connectionState=\(connectionState.rawValue)")
        #endif
        // The session this request goes to, so a late failure can never drop
        // the session of an account switched to while it was waiting. Read
        // before connecting: a switch during the connect must not move it.
        let sessionKey = Self.activeSignerKey()
        guard Self.isUserAction(eventJSON: eventJSON) else {
            return try await signThroughSession(eventJSON, sessionKey: sessionKey, stillWanted: nil)
        }
        // Something the person did. Each try gets SignerAnswerDeadline's time
        // (longer for a FIPS signer that may need waking), not up to four
        // minutes of stacked bridge timeouts (meshign#33). A try with no
        // answer is asked again, quietly, for up to SignerRetryPlan's window:
        // iOS closes Meshign's waits, and a request sent then lands only once
        // iOS reopens one or the phone is used (Meshign e5c1199a step 3).
        lastUserActionError = nil
        let seconds = SignerAnswerDeadline.userActionSeconds(bunkerLink: ConfigService.shared.config.nip46BunkerURI)
        let retry = SignerRetry()
        let hint = beginUserWait()
        beginSignerRetry(retry)
        defer {
            endSignerRetry(retry)
            endUserWait(hint)
        }
        do {
            return try await retry.run(
                tryDeadline: seconds,
                cancelledError: NIP46Error.cancelled,
                windowError: { _ in NIP46Error.noAnswer(seconds: Int(SignerRetryPlan.windowSeconds)) },
                isRetryable: { NIP46Error.meansNoAnswer($0) },
                onRetrying: {
                    self.refreshSignerRetrying()
                    RelayProcessManager.shared.addLog("NIP-46: signer did not answer a request you made within \(Int(seconds)) s, still trying", level: "WARN")
                },
                onLateAnswer: {
                    RelayProcessManager.shared.addLog("NIP-46: dropped a signer answer that came after the request was settled or cancelled", level: "INFO")
                }
            ) { tryNumber, stillWanted in
                if tryNumber > 1 {
                    RelayProcessManager.shared.addLog("NIP-46: asking the signer again (try \(tryNumber))", level: "INFO")
                }
                return try await self.signThroughSession(eventJSON, sessionKey: sessionKey, stillWanted: stillWanted)
            }
        } catch {
            lastUserActionError = error as? NIP46Error
            throw error
        }
    }

    /// `signEvent` without the deadline. `stillWanted`: for a thing the
    /// person did, false once a newer try, an answer or Cancel took over;
    /// then nothing is sent.
    private func signThroughSession(_ eventJSON: String, sessionKey: String, stillWanted: (@MainActor () -> Bool)?) async throws -> String {
        try await ensureConnected()
        // The log-in alone outlasted this try: a newer try (or Cancel) has
        // taken over, so don't put a second request in front of the signer.
        if let stillWanted, !stillWanted() { throw NIP46Error.noAnswer(seconds: 0) }
        let userAction = stillWanted != nil
        do {
            return try await signerRequest(userAction: userAction, queued: Self.waitsInBackgroundQueue(eventJSON: eventJSON), showsWait: false) {
                // After the queue wait, sign through the session recorded
                // above, never whichever is active now: a switch to another
                // bunker account meanwhile would put this request in front of
                // that account's signer (signer audit 2026-11-05 #1).
                switch NIP46SessionChoice.route(recorded: sessionKey) {
                case .recorded(let key):
                    return try await self.callGo { withCStrings([key, eventJSON], { p in NIP46SignEventWithC(p[0], p[1]) })}
                case .active:
                    return try await self.callGo { withCStrings([eventJSON], { p in NIP46SignEventC(p[0]) })}
                }
            }
        } catch let error as NIP46Error {
            // Only something the person did (a post, a reaction): background
            // requests such as relay AUTH routinely go unanswered and say
            // nothing about the session.
            if userAction, case .timeout = error { await recheckSession(sessionKey) }
            if userAction, case .offline = error { await recheckSession(sessionKey) }
            throw error
        }
    }

    /// The Go-side key of the active account's signer session.
    static func activeSignerKey() -> String {
        let config = ConfigService.shared.config
        return signerKey(bunkerURI: config.nip46BunkerURI, signerPubkey: config.nip46SignerPubkey)
    }

    static func signerKey(bunkerURI: String, signerPubkey: String) -> String {
        HavenConfig.signerSessionKey(bunkerURI: bunkerURI, signerPubkey: signerPubkey)
    }

    /// Closes one signer's Go session, e.g. when its account is paired again
    /// with a new link: switching to it must then log in with that link.
    static func dropSession(signerKey: String) {
        guard !signerKey.isEmpty else { return }
        withCStrings([signerKey], { p in NIP46DropC(p[0]) })
        FipsSignerLink.release(signer: signerKey)
    }

    /// A post the signer never answered may mean a broken session: a relay can
    /// close the reply subscription for good, or the reply listener can sit in
    /// a long redial backoff after an outage. It may also just mean nobody
    /// approved it in time. One ping tells them apart; only if that fails too
    /// is the session dropped, so the next request logs in afresh. (Pings
    /// alone no longer drop sessions — a sleeping signer app misses them.)
    private func recheckSession(_ sessionKey: String) async {
        guard !sessionKey.isEmpty, connectionState == .connected, outstandingRequests == 0,
              Self.activeSignerKey() == sessionKey else { return }
        if (try? await ping()) != nil { return }
        // Re-check: a switch or another request may have moved on meanwhile.
        guard connectionState == .connected, outstandingRequests == 0,
              Self.activeSignerKey() == sessionKey else { return }
        Self.dropSession(signerKey: sessionKey)
        connectionState = .error
        connectedSignerPubkey = nil
        #if DEBUG
        print("NIP46Service: signer did not answer a request or a ping; dropped the session, next request logs in again")
        #endif
        RelayProcessManager.shared.addLog("NIP-46: Signer did not answer — will log in again on the next request", level: "ERROR")
    }

    func getPublicKey() async throws -> String {
        guard connectionState == .connected else { throw NIP46Error.notConnected }
        return try await callGo { NIP46GetPublicKeyC() }
    }

    func ping() async throws {
        guard connectionState == .connected else { throw NIP46Error.notConnected }
        let result: Int32 = await Task.detached { NIP46PingC() }.value
        guard result == 0 else { throw NIP46Error.invalidResponse }
        lastSignerAnswer = Date()
    }

    func nip04Encrypt(thirdPartyPubkey: String, plaintext: String) async throws -> String {
        let sessionKey = Self.activeSignerKey()
        try await ensureConnected()
        return try await signerRequest(userAction: false, queued: false) {
            try await self.crypt("nip04_encrypt", recorded: sessionKey, peer: thirdPartyPubkey, text: plaintext) {
                withCStrings([thirdPartyPubkey, plaintext], { p in NIP46NIP04EncryptC(p[0], p[1]) })
            }
        }
    }

    func nip04Decrypt(thirdPartyPubkey: String, ciphertext: String) async throws -> String {
        let sessionKey = Self.activeSignerKey()
        try await ensureConnected()
        return try await signerRequest(userAction: false) {
            try await self.crypt("nip04_decrypt", recorded: sessionKey, peer: thirdPartyPubkey, text: ciphertext) {
                withCStrings([thirdPartyPubkey, ciphertext], { p in NIP46NIP04DecryptC(p[0], p[1]) })
            }
        }
    }

    func nip44Encrypt(thirdPartyPubkey: String, plaintext: String) async throws -> String {
        let sessionKey = Self.activeSignerKey()
        try await ensureConnected()
        return try await signerRequest(userAction: false, queued: false) {
            try await self.crypt("nip44_encrypt", recorded: sessionKey, peer: thirdPartyPubkey, text: plaintext) {
                withCStrings([thirdPartyPubkey, plaintext], { p in NIP46NIP44EncryptC(p[0], p[1]) })
            }
        }
    }

    func nip44Decrypt(thirdPartyPubkey: String, ciphertext: String) async throws -> String {
        let sessionKey = Self.activeSignerKey()
        try await ensureConnected()
        return try await signerRequest(userAction: false) {
            try await self.crypt("nip44_decrypt", recorded: sessionKey, peer: thirdPartyPubkey, text: ciphertext) {
                withCStrings([thirdPartyPubkey, ciphertext], { p in NIP46NIP44DecryptC(p[0], p[1]) })
            }
        }
    }

    /// One NIP-04/NIP-44 call through the recorded session (NIP46CryptWithC),
    /// or the active one when none was recorded (NIP46SessionChoice).
    private func crypt(_ op: String, recorded: String, peer: String, text: String,
                       active: @escaping @Sendable () -> UnsafeMutablePointer<CChar>?) async throws -> String {
        switch NIP46SessionChoice.route(recorded: recorded) {
        case .recorded(let key):
            return try await callGo { withCStrings([key, op, peer, text], { p in NIP46CryptWithC(p[0], p[1], p[2], p[3]) }) }
        case .active:
            return try await callGo(active)
        }
    }

    /// Ensures the NIP-46 connection is active, reconnecting if it dropped.
    private func ensureConnected() async throws {
        if connectionState == .connected { return }

        // If a connection is already in progress, wait for it to complete
        // rather than starting a redundant connect() that will tear down
        // the in-progress Go session behind the NIP-46 mutex.
        if connectionState == .connecting {
            if let task = connectTask {
                _ = try await task.value
            } else {
                for _ in 0..<60 {  // up to 30 seconds
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if connectionState == .connected { return }
                    if connectionState != .connecting { break }
                }
            }
            guard connectionState == .connected else {
                throw NIP46Error.notConnected
            }
            return
        }

        #if DEBUG
        print("NIP46Service: ensureConnected – state=\(connectionState.rawValue), attempting reconnect…")
        #endif
        do {
            try await connect()
        } catch {
            #if DEBUG
            print("NIP46Service: ensureConnected reconnect failed: \(error.localizedDescription)")
            #endif
            throw error
        }
        guard connectionState == .connected else {
            throw NIP46Error.notConnected
        }
    }
}
