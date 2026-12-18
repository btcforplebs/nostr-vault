import Foundation
import Combine

extension NWCService {
    /// The wallet's balance in msats. `uri` asks a link that isn't saved yet
    /// (the Wallet screen tests a pasted link before keeping it). `timeout`
    /// gives a sleeping wallet time to wake (WalletAppRules).
    static func getBalance(uri: String? = nil, timeout: TimeInterval = WalletAppRules.readWait) async throws -> Int {
        let nwcURI = uri ?? ConfigService.shared.config.nwcURI
        guard !nwcURI.isEmpty else { throw NWCError.invalidURI }
        
        let connData = try parseURI(nwcURI)
        
        // 1. Prepare NWC Request payload
        let request = NWCRequest(method: "get_balance", params: nil)
        let requestData = try JSONEncoder().encode(request)
        guard let requestString = String(data: requestData, encoding: .utf8) else {
            throw NWCError.encryptionError
        }
        
        // 2. Encrypt Payload using NIP-04
        let encryptedPayload = try connData.encrypt(requestString)
        
        // 3. Create Nostr Event (Kind 23194)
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
        
        guard let signedCStr = withCStrings([eventJsonStr, connData.secret], { p in SignEventC(p[0], p[1]) }) else {
            throw NWCError.encryptionError
        }
        let signedJsonStr = String(cString: signedCStr)
        free(signedCStr)
        
        guard let signedData = signedJsonStr.data(using: .utf8),
              let signedEvent = try? JSONDecoder().decode(NostrEvent.self, from: signedData) else {
            throw NWCError.encryptionError
        }
        
        // 4. Send via WebSocket: the relay, or for FIPSWC the loopback stream to Zeus.
        let socketURL = try await connData.socketURL()
        let wait = connData.answerWait(timeout)
        return try await withCheckedThrowingContinuation { continuation in
            let wsClient = WebSocketClient()
            wsClient.isTemporary = true
            var isCompleted = false
            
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
            
            var cancellable: Any? = nil
            cancellable = wsClient.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { message in
                    guard !isCompleted else { return }
                    if let data = message.data(using: .utf8),
                       let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                       array.count >= 2,
                       let type = array[0] as? String {

                        if let refused = connData.doorRefusal(array, requestId: signedEvent.id, subId: subId) {
                            isCompleted = true
                            wsClient.disconnect()
                            continuation.resume(throwing: refused)
                            return
                        }
                        RelayProcessManager.shared.addLog("NWC: Received balance \(type) from relay", level: "INFO")
                        
                        if type == "EVENT",
                           array.count >= 3,
                           let eventDict = array[2] as? [String: Any],
                           // Only our wallet's signed reply to this request counts.
                           NWCReply.isReply(eventDict, walletPubkey: connData.pubkey, requestId: signedEvent.id,
                                            sigValid: { NostrEventVerifier.isValid($0) }),
                           let eventData = try? JSONSerialization.data(withJSONObject: eventDict),
                           let responseEvent = try? JSONDecoder().decode(NostrEvent.self, from: eventData) {
                            
                            do {
                                let decryptedStr = try connData.decrypt(responseEvent.content)
                                #if DEBUG
                                print("NWC: Decrypted balance payload: \(decryptedStr)")
                                #endif
                                
                                if let decData = decryptedStr.data(using: .utf8) {
                                    let responseObj = try JSONDecoder().decode(NWCResponse.self, from: decData)
                                    isCompleted = true
                                    wsClient.disconnect()
                                    _ = cancellable
                                    connData.answered(errorCode: responseObj.error?.code)
                                    if let nwcErr = responseObj.error {
                                        RelayProcessManager.shared.addLog("NWC: Balance error from relay: \(nwcErr.message)", level: "ERROR")
                                        continuation.resume(throwing: NSError(domain: "NWC", code: 1, userInfo: [NSLocalizedDescriptionKey: nwcErr.message, "code": nwcErr.code]))
                                    } else if let balanceVal = responseObj.result?["balance"]?.value {
                                        RelayProcessManager.shared.addLog("NWC: Extracted balance value: \(balanceVal)", level: "INFO")
                                        if let balance = balanceVal as? Int {
                                            continuation.resume(returning: balance)
                                        } else if let balanceStr = balanceVal as? String, let balance = Int(balanceStr) {
                                            continuation.resume(returning: balance)
                                        } else if let balanceDbl = balanceVal as? Double {
                                            continuation.resume(returning: Int(balanceDbl))
                                        } else {
                                            continuation.resume(throwing: NWCError.invalidResponse)
                                        }
                                    } else {
                                        continuation.resume(throwing: NWCError.invalidResponse)
                                    }
                                }
                            } catch {
                                RelayProcessManager.shared.addLog("NWC: Balance decode failed: \(error)", level: "ERROR")
                                isCompleted = true
                                wsClient.disconnect()
                                let nwcError: NWCError = (error is NIP04Service.NIP04Error || error is NIP44Service.NIP44Error) ? .encryptionError : .responseDecodeError
                                continuation.resume(throwing: nwcError)
                            }
                        } else if type == "NOTICE", array.count >= 2, let msg = array[1] as? String {
                            RelayProcessManager.shared.addLog("NWC: Balance NOTICE: \(msg)", level: "WARN")
                        } else if type == "OK" {
                            RelayProcessManager.shared.addLog("NWC: Balance OK response: \(array.count > 2 ? String(describing: array[2]) : "no message")", level: "INFO")
                        } else {
                            #if DEBUG
                            print("NWCService: Unhandled balance message type \(type)")
                            #endif
                        }
                    } else {
                        #if DEBUG
                        print("NWCService: Could not parse raw balance message: \(message)")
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
                        RelayProcessManager.shared.addLog("NWC: Balance WebSocket connected", level: "INFO")
                        RelayProcessManager.shared.addLog("NWC: Sending balance request", level: "DEBUG")
                        wsClient.send(text: subStr)
                        wsClient.send(text: reqStr)
                    } else if state == .error {
                        if !isCompleted {
                            isCompleted = true
                            RelayProcessManager.shared.addLog("NWC: Balance connection error", level: "ERROR")
                            continuation.resume(throwing: connData.notConnectedError())
                        }
                    } else if state == .disconnected {
                        if !isCompleted {
                            isCompleted = true
                            RelayProcessManager.shared.addLog("NWC: Balance WebSocket disconnected prematurely", level: "ERROR")
                            continuation.resume(throwing: connData.notConnectedError())
                        }
                    }
                }
            
            RelayProcessManager.shared.addLog("NWC: Connecting for balance to \(connData.logHost)...", level: "INFO")
            wsClient.connect(url: socketURL)
            
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                if !isCompleted {
                    isCompleted = true
                    wsClient.disconnect()
                    _ = cancellable
                    _ = stateCancellable
                    RelayProcessManager.shared.addLog("NWC: Connection or response timeout after \(Int(wait))s", level: "ERROR")
                    continuation.resume(throwing: connData.noAnswerError())
                }
            }
        }
    }
}
