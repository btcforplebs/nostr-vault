import Foundation
import Combine

extension NWCService {
    static func payInvoice(bolt11: String) async throws -> String {
        let nwcURI = ConfigService.shared.config.nwcURI
        guard !nwcURI.isEmpty else { throw NWCError.invalidURI }
        
        let connData = try parseURI(nwcURI)
        
        // 1. Prepare NWC Request payload
        let request = NWCRequest(method: "pay_invoice", params: NWCRequest.NWCParams(invoice: bolt11))
        let requestData = try JSONEncoder().encode(request)
        guard let requestString = String(data: requestData, encoding: .utf8) else {
            throw NWCError.encryptionError
        }
        
        // 2. Encrypt Payload using NIP-04 (Wallet Secret is our private key, Wallet Pubkey is remote)
        let encryptedPayload = try NIP04Service.encrypt(
            plaintext: requestString,
            remotePubkey: connData.pubkey,
            localPrivkey: connData.secret
        )
        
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
            "tags": [["p", connData.pubkey]]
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
        return try await withCheckedThrowingContinuation { continuation in
            let wsClient = WebSocketClient()
            wsClient.isTemporary = true
            var isCompleted = false
            // Once `pay_invoice` is out the wallet may pay at any time, so no answer from here on
            // is "may still pay" (ZapWaitOutcome), not a failure.
            var requestSent = false
            let noAnswer: () -> Error = {
                ZapWaitOutcome.noAnswer(requestSent: requestSent) == .pending ? NWCError.sentNoReply : NWCError.notConnected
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
            let subFilter: [String: Any] = [
                "kinds": [23195],
                "authors": [connData.pubkey],
                "#e": [signedEvent.id]
            ]
            let subMsg = ["REQ", subId, subFilter] as [Any]
            guard let subData = try? JSONSerialization.data(withJSONObject: subMsg),
                  let subStr = String(data: subData, encoding: .utf8) else {
                continuation.resume(throwing: NWCError.invalidResponse)
                return
            }
            
            var cancellable: Any? = nil
            cancellable = wsClient.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { message in
                    guard !isCompleted else { return }
                    if let data = message.data(using: .utf8),
                       let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                       array.count >= 2,
                       let type = array[0] as? String {
                        
                        RelayProcessManager.shared.addLog("NWC: Received \(type) from relay", level: "INFO")
                        
                        if type == "EVENT",
                           array.count >= 3,
                           let eventDict = array[2] as? [String: Any],
                           let eventData = try? JSONSerialization.data(withJSONObject: eventDict),
                           let responseEvent = try? JSONDecoder().decode(NostrEvent.self, from: eventData) {
                            
                            // Decrypt response
                            do {
                                let decryptedStr = try NIP04Service.decrypt(
                                    ciphertext: responseEvent.content,
                                    remotePubkey: connData.pubkey,
                                    localPrivkey: connData.secret
                                )
                                #if DEBUG
                                print("NWC: Decrypted response payload: \(decryptedStr)")
                                #endif
                                
                                if let decData = decryptedStr.data(using: .utf8) {
                                    let responseObj = try JSONDecoder().decode(NWCResponse.self, from: decData)
                                    isCompleted = true
                                    wsClient.disconnect()
                                    _ = cancellable // extend lifetime
                                    // Only a preimage proves the payment. A reply with
                                    // neither a preimage nor an error is not counted as paid.
                                    if let preimage = (responseObj.result?["preimage"]?.value as? String)?
                                        .trimmingCharacters(in: .whitespaces), !preimage.isEmpty {
                                        continuation.resume(returning: preimage)
                                    } else if let nwcErr = responseObj.error {
                                        RelayProcessManager.shared.addLog("NWC: Relay returned error: \(nwcErr.message)", level: "ERROR")
                                        continuation.resume(throwing: NSError(domain: "NWC", code: 1, userInfo: [NSLocalizedDescriptionKey: nwcErr.message]))
                                    } else {
                                        RelayProcessManager.shared.addLog("NWC: pay_invoice reply had no preimage; waiting for the receipt", level: "WARN")
                                        continuation.resume(throwing: NWCError.noPreimage)
                                    }
                                }
                            } catch {
                                RelayProcessManager.shared.addLog("NWC: Failed to decrypt or decode response: \(error)", level: "ERROR")
                                isCompleted = true
                                wsClient.disconnect()
                                let nwcError: NWCError = (error is NIP04Service.NIP04Error) ? .encryptionError : .responseDecodeError
                                continuation.resume(throwing: nwcError)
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
            
            var stateCancellable: Any? = nil
            stateCancellable = wsClient.$connectionState
                .removeDuplicates()
                .dropFirst()
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        RelayProcessManager.shared.addLog("NWC: WebSocket connected to \(connData.relayURL.host ?? "relay")", level: "INFO")
                        RelayProcessManager.shared.addLog("NWC: Sending request", level: "DEBUG")
                        wsClient.send(text: subStr)
                        wsClient.send(text: reqStr)
                        requestSent = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + ZapWait.reply) {
                            if !isCompleted {
                                isCompleted = true
                                wsClient.disconnect()
                                _ = cancellable
                                _ = stateCancellable
                                RelayProcessManager.shared.addLog("NWC: No reply \(Int(ZapWait.reply))s after pay_invoice; the wallet may still pay", level: "WARN")
                                continuation.resume(throwing: NWCError.sentNoReply)
                            }
                        }
                    } else if state == .error {
                        if !isCompleted {
                            isCompleted = true
                            RelayProcessManager.shared.addLog("NWC: Connection error (request sent: \(requestSent))", level: "ERROR")
                            continuation.resume(throwing: noAnswer())
                        }
                    } else if state == .disconnected {
                        if !isCompleted {
                            isCompleted = true
                            RelayProcessManager.shared.addLog("NWC: WebSocket disconnected prematurely (request sent: \(requestSent))", level: "ERROR")
                            continuation.resume(throwing: noAnswer())
                        }
                    }
                }
            
            RelayProcessManager.shared.addLog("NWC: Connecting to \(connData.relayURL.absoluteString)...", level: "INFO")
            wsClient.connect(url: connData.relayURL)
            
            // Not even sent within ZapWait.connect: nothing reached the wallet. Once sent, the
            // ZapWait.reply timer above takes over.
            DispatchQueue.main.asyncAfter(deadline: .now() + ZapWait.connect) {
                if !isCompleted && !requestSent {
                    isCompleted = true
                    wsClient.disconnect()
                    _ = cancellable
                    _ = stateCancellable
                    RelayProcessManager.shared.addLog("NWC: Couldn't reach the wallet's relay in \(Int(ZapWait.connect))s; nothing was sent", level: "ERROR")
                    continuation.resume(throwing: NWCError.notConnected)
                }
            }
        }
    }
}
