import Foundation
import Combine

extension NWCService {
    /// `metadata` rides along unchanged: a zap sends its 9734 so the wallet
    /// can show the note (WalletAppRules.payMetadata).
    /// `started`: the wallet a zap or boost began with. With its link gone, nothing is sent.
    static func payInvoice(bolt11: String, metadata: [String: String]? = nil, started: PayingWallet? = nil) async throws -> String {
        let nwcURI = ConfigService.shared.config.nwcURI
        let turn = linkTurn
        guard started?.holdsLink(turn: turn, linked: !nwcURI.isEmpty) ?? true else { throw NWCError.walletDisconnected }
        guard !nwcURI.isEmpty else { throw NWCError.invalidURI }
        
        let connData = try parseURI(nwcURI)
        
        // 1. Prepare NWC Request payload
        let request = NWCRequest(method: "pay_invoice", params: NWCRequest.NWCParams(invoice: bolt11, metadata: metadata))
        let requestData = try JSONEncoder().encode(request)
        guard let requestString = String(data: requestData, encoding: .utf8) else {
            throw NWCError.encryptionError
        }
        
        // 2. Encrypt Payload (Wallet Secret is our private key, Wallet Pubkey is remote):
        // NIP-04 to a relay wallet, NIP-44 to a FIPSWC door.
        let encryptedPayload = try connData.encrypt(requestString)
        
        // 3. Create Nostr Event (Kind 23194)
        // We need a local pubkey derived from the secret
        guard let localPubkeyCStr = withCStrings([connData.secret], { p in GetPublicKeyC(p[0]) }) else {
            throw NWCError.encryptionError
        }
        let localPubkey = String(cString: localPubkeyCStr)
        free(localPubkeyCStr)
        
        let eventDict: [String: Any] = [
            "pubkey": localPubkey,
            "created_at": Int64(Date().timeIntervalSince1970),
            "kind": 23194,
            "content": encryptedPayload,
            "tags": connData.requestTags
        ]
        
        guard let eventJsonData = try? JSONSerialization.data(withJSONObject: eventDict),
              let eventJsonStr = String(data: eventJsonData, encoding: .utf8) else {
            throw NWCError.encryptionError
        }
        
        // Sign event using the secret
        guard let signedCStr = withCStrings([eventJsonStr, connData.secret], { p in SignEventC(p[0], p[1]) }) else {
            throw NWCError.encryptionError
        }
        let signedJsonStr = String(cString: signedCStr)
        free(signedCStr)
        
        guard let signedData = signedJsonStr.data(using: .utf8),
              let signedEvent = try? JSONDecoder().decode(NostrEvent.self, from: signedData) else {
            throw NWCError.encryptionError
        }
        
        // 4. Send via WebSocket and await response
        // A Zeus link may get "Open Zeus" (ZeusWakeRules): Zeus only answers while it runs.
        let zeus = await MainActor.run { ZeusWakeRules.offers(app: WalletAppTag.app()) }
        let wakeId = signedEvent.id
        // The relay, or for FIPSWC the loopback stream to Zeus. A FIPSWC
        // failure here throws before anything is sent: never a relay.
        let socketURL: URL
        do { socketURL = try await connData.socketURL() } catch {
            throw turn == linkTurn ? error : NWCError.walletDisconnected
        }
        guard turn == linkTurn else { throw NWCError.walletDisconnected }
        return try await withCheckedThrowingContinuation { continuation in
            let wsClient = WebSocketClient()
            wsClient.isTemporary = true
            var isCompleted = false
            // Once `pay_invoice` is out the wallet may pay at any time, so no answer from here on
            // is "may still pay" (ZapWaitOutcome), not a failure.
            var copiesSent = 0
            var requestSent: Bool { copiesSent > 0 }
            // A refusal that isn't final (ZeusWakeRules.refusalIsFinal), held for a paid reply.
            var refusalHeld = false
            // Back from Zeus with no reply: the next connect sends the same request again.
            var resending = false
            // Replacing the socket reports the old one closing: not the end of the wait.
            var reconnecting = false
            // Only the newest reply timer may end the wait; a re-send arms a new one.
            var replyGen = 0
            var cancellable: AnyCancellable? = nil
            var stateCancellable: AnyCancellable? = nil
            // The wallet this payment started with was disconnected or replaced. Main queue only.
            func linkGone() -> Bool { MainActor.assumeIsolated { turn != linkTurn } }
            let noAnswer: () -> Error = {
                if refusalHeld { return NWCError.refusedAfterResend }
                if !requestSent && linkGone() { return NWCError.walletDisconnected }
                return ZapWaitOutcome.noAnswer(requestSent: requestSent) == .pending ? NWCError.sentNoReply : connData.notConnectedError()
            }
            let started = Date()
            // Main queue only (every caller below runs there).
            func waitEnds() -> Bool {
                let away = zeus && MainActor.assumeIsolated { ZeusWake.shared.isAway(wakeId) }
                return ZeusWakeRules.waitEnds(away: away, waited: Date().timeIntervalSince(started))
            }
            func complete(_ result: Result<String, Error>) {
                guard !isCompleted else { return }
                isCompleted = true
                wsClient.disconnect()
                if zeus { MainActor.assumeIsolated { ZeusWake.shared.finish(wakeId) } }
                // Dropping the subscriptions breaks the client -> sink -> client cycle.
                cancellable = nil
                stateCancellable = nil
                continuation.resume(with: result)
            }
            func refuse(_ error: Error) {
                guard !ZeusWakeRules.refusalIsFinal(copiesSent: copiesSent) else { complete(.failure(error)); return }
                guard !refusalHeld else { return }
                refusalHeld = true
                RelayProcessManager.shared.addLog("NWC: Refused after a second copy went out; the first may still pay", level: "WARN")
                DispatchQueue.main.asyncAfter(deadline: .now() + ZeusWakeRules.refusalHold) { complete(.failure(noAnswer())) }
            }
            func armReplyTimer(_ wait: TimeInterval) {
                replyGen += 1
                let gen = replyGen
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    guard gen == replyGen, !isCompleted else { return }
                    // In Zeus: the return re-sends and arms a new timer; look again meanwhile.
                    guard waitEnds() else { armReplyTimer(ZeusWakeRules.offerAfter); return }
                    RelayProcessManager.shared.addLog("NWC: No reply \(Int(wait))s after pay_invoice; the wallet may still pay", level: "WARN")
                    complete(.failure(noAnswer()))
                }
            }
            
            let reqMsg = ["EVENT", [
                "id": signedEvent.id,
                "pubkey": signedEvent.pubkey,
                "created_at": signedEvent.created_at,
                "kind": signedEvent.kind,
                "tags": signedEvent.tags,
                "content": signedEvent.content,
                "sig": signedEvent.sig
            ] as [String : Any]] as [Any]
            
            guard let reqData = try? JSONSerialization.data(withJSONObject: reqMsg),
                  let reqStr = String(data: reqData, encoding: .utf8) else {
                continuation.resume(throwing: NWCError.invalidResponse)
                return
            }
            
            let subId = UUID().uuidString
            let subFilter = connData.replyFilter(requestId: signedEvent.id, client: localPubkey)
            let subMsg = ["REQ", subId, subFilter] as [Any]
            guard let subData = try? JSONSerialization.data(withJSONObject: subMsg),
                  let subStr = String(data: subData, encoding: .utf8) else {
                continuation.resume(throwing: NWCError.invalidResponse)
                return
            }

            if zeus {
                MainActor.assumeIsolated {
                    ZeusWake.shared.register(wakeId) {
                        // Disconnected since: no second copy; the wait goes on as it was.
                        guard !isCompleted, !linkGone(),
                              ZeusWakeRules.resendsOnReturn(sent: requestSent, answered: isCompleted) else { return }
                        // A fresh socket: the old one may have died while the app was away.
                        RelayProcessManager.shared.addLog("NWC: Back with no reply from Zeus; sending the same request again", level: "INFO")
                        resending = true
                        reconnecting = true
                        // A reconnect that never comes up still ends, as "may still pay".
                        armReplyTimer(ZeusWakeRules.afterReturn)
                        wsClient.connect(url: socketURL)
                    }
                }
            }
            
            cancellable = wsClient.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { message in
                    guard !isCompleted else { return }
                    if let data = message.data(using: .utf8),
                       let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                       array.count >= 2,
                       let type = array[0] as? String {

                        // The door turned this copy away: it never reached the wallet.
                        if let refused = connData.doorRefusal(array, requestId: signedEvent.id, subId: subId) {
                            refuse(refused)
                            return
                        }
                        RelayProcessManager.shared.addLog("NWC: Received \(type) from \(connData.logHost)", level: "INFO")
                        
                        if type == "EVENT", array.count >= 3, let eventDict = array[2] as? [String: Any] {
                            // Only our wallet's signed reply to this request counts, and
                            // only a preimage that hashes to the invoice's payment hash
                            // proves payment. Anything else is ignored, so the wait ends
                            // as "may still pay" and never invites a second payment.
                            let answer = NWCReply.payAnswer(
                                eventDict,
                                walletPubkey: connData.pubkey,
                                requestId: signedEvent.id,
                                invoice: bolt11,
                                sigValid: { NostrEventVerifier.isValid($0) },
                                decrypt: { try connData.decrypt($0) }
                            )
                            switch answer {
                            case .ignore:
                                RelayProcessManager.shared.addLog("NWC: Ignored an event that isn't our wallet's reply", level: "WARN")
                                return
                            case .paid(let preimage):
                                connData.answered()
                                complete(.success(preimage))
                            case .walletError(let code, let message):
                                connData.answered(errorCode: code)
                                RelayProcessManager.shared.addLog("NWC: Wallet returned \(code ?? "no code"): \(message)", level: "ERROR")
                                refuse(NWCError.walletError(code: code, message: message))
                            case .unproven:
                                RelayProcessManager.shared.addLog("NWC: pay_invoice reply didn't prove payment; waiting for the receipt", level: "WARN")
                                complete(.failure(NWCError.noPreimage))
                            }
                        } else if type == "OK" {
                            RelayProcessManager.shared.addLog("NWC: OK response: \(array.count > 2 ? String(describing: array[2]) : "no message")", level: "INFO")
                        } else if type == "NOTICE", array.count >= 2, let msg = array[1] as? String {
                            RelayProcessManager.shared.addLog("NWC: NOTICE from relay: \(msg)", level: "WARN")
                        } else if type == "AUTH" {
                            #if DEBUG
                            // Never answered as the account: a 22242 from your npub would tie it
                            // to this NWC client key and every payment on it (PR 3210 review).
                            print("NWCService: Relay requested AUTH (not answered)")
                            #endif
                        } else {
                            #if DEBUG
                            print("NWCService: Unhandled message type \(type) or malformed payload")
                            #endif
                        }
                    } else {
                        #if DEBUG
                        print("NWCService: Could not parse raw message: \(message)")
                        #endif
                    }
                }
            
            stateCancellable = wsClient.$connectionState
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { state in
                    guard !isCompleted else { return }
                    if state == .connected {
                        reconnecting = false
                        RelayProcessManager.shared.addLog("NWC: WebSocket connected to \(connData.logHost)", level: "INFO")
                        guard NWCLinkTurn.onConnected(linkGone: linkGone(), requestSent: requestSent) == .send else {
                            RelayProcessManager.shared.addLog("NWC: The wallet was disconnected; not sending (request sent before: \(requestSent))", level: "WARN")
                            complete(.failure(noAnswer()))
                            return
                        }
                        RelayProcessManager.shared.addLog("NWC: Sending request", level: "DEBUG")
                        // The same signed event every time: same id, same invoice.
                        wsClient.send(text: subStr)
                        wsClient.send(text: reqStr)
                        let first = !requestSent
                        copiesSent += 1
                        armReplyTimer(resending ? ZeusWakeRules.afterReturn : ZapWait.reply)
                        if zeus && first {
                            DispatchQueue.main.asyncAfter(deadline: .now() + ZeusWakeRules.offerAfter) {
                                guard !isCompleted else { return }
                                RelayProcessManager.shared.addLog("NWC: No reply from Zeus in \(Int(ZeusWakeRules.offerAfter))s; offering Open Zeus", level: "INFO")
                                MainActor.assumeIsolated { ZeusWake.shared.show(wakeId) }
                            }
                        }
                    } else if state == .error || state == .disconnected {
                        // In Zeus: iOS may close the socket; the return opens a new one.
                        if reconnecting { return }
                        guard waitEnds() else {
                            RelayProcessManager.shared.addLog("NWC: Socket closed while away in Zeus; reconnecting on return", level: "INFO")
                            return
                        }
                        RelayProcessManager.shared.addLog("NWC: \(state == .error ? "Connection error" : "WebSocket disconnected prematurely") (request sent: \(requestSent))", level: "ERROR")
                        complete(.failure(noAnswer()))
                    }
                }
            
            RelayProcessManager.shared.addLog("NWC: Connecting to \(connData.logHost)...", level: "INFO")
            wsClient.connect(url: socketURL)
            
            // Not even sent within ZapWait.connect: nothing reached the wallet. Once sent, the
            // reply timer above takes over.
            DispatchQueue.main.asyncAfter(deadline: .now() + ZapWait.connect) {
                if !isCompleted && !requestSent {
                    RelayProcessManager.shared.addLog("NWC: Couldn't reach the wallet's relay in \(Int(ZapWait.connect))s; nothing was sent", level: "ERROR")
                    complete(.failure(noAnswer()))
                }
            }
        }
    }
}
