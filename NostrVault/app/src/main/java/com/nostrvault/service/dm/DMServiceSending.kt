package com.nostrvault.service

import android.util.Log
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*
import java.util.UUID
import com.nostrvault.service.DMService.Companion.TAG

    /**
     * @param file a locked photo ([DMFile]): sent as a kind 15 file message whose content is its
     *   link, and shown here as its link with what opens it. [content] is unused then.
     */
    internal suspend fun DMService.sendNIP17DM(content: String, recipientHexPubkey: String, file: DMFileSend? = null, replyTo: String? = null, account: String) {
        val generation = switchGeneration
        requireStillSending(generation, account)
        val cacheKey = loadedCacheKey
        // One exact time, so your copy and theirs are the same rumor, with the id a reaction names.
        val at = maxOf(System.currentTimeMillis() / 1000, file?.notBefore ?: 0)
        val rumor = (file?.let { DMRumor.file(it.message, it.notBefore) } ?: DMRumor()).copy(at = at, replyTo = replyTo)
        val shown = file?.message?.shown ?: content
        @Suppress("NAME_SHADOWING") val content = file?.message?.content ?: content

        // Optimistic UI update
        val optimisticId = UUID.randomUUID().toString()
        val optimisticMessage = DMMessage(
            id = optimisticId,
            content = shown,
            timestamp = at,
            senderPubkey = account,
            isFromMe = true,
            isNIP04 = false,
            sendState = DMSendState.SENDING,
            // A locked photo's link carries its key: never resent as words.
            resendText = if (file == null) content else null,
            rumorId = rumor.id(account, recipientHexPubkey, content),
            replyTo = rumor.replyTo,
        )
        withContext(Dispatchers.Main.immediate) {
            addMessageToConversation(recipientHexPubkey, optimisticMessage)
        }

        // Create gift wraps in background
        withContext(Dispatchers.IO) {
            var publishing = false
            try {
                val ownHexPubkey = account

                val recipientEvent: String
                val selfEvent: String

                when (dmCryptoMode()) {
                    DMCrypto.AMBER -> {
                        // Amber mode: delegate NIP-44 encrypt + seal signing to Amber
                        recipientEvent = NIP17Service.createGiftWrappedDMWithAmber(
                            content = content,
                            senderPubkey = ownHexPubkey,
                            recipientPubkey = recipientHexPubkey,
                            amberSignerService = amberSignerService,
                            rumor = rumor,
                        ) ?: throw Exception("Failed to create recipient wrap via Amber")
                        selfEvent = NIP17Service.createGiftWrappedDMWithAmber(
                            content = content,
                            senderPubkey = ownHexPubkey,
                            recipientPubkey = recipientHexPubkey,
                            giftWrapRecipient = ownHexPubkey,
                            amberSignerService = amberSignerService,
                            rumor = rumor,
                        ) ?: throw Exception("Failed to create self wrap via Amber")
                    }
                    DMCrypto.BUNKER -> {
                        // One seal at a time: two concurrent sign requests to the
                        // same remote signer is how a bunker session gets wedged.
                        recipientEvent = createGiftWrappedDMWithBunker(
                            content = content,
                            senderPubkey = ownHexPubkey,
                            recipientPubkey = recipientHexPubkey,
                            rumor = rumor,
                        ) ?: throw Exception("Your signer could not seal this message")
                        selfEvent = createGiftWrappedDMWithBunker(
                            content = content,
                            senderPubkey = ownHexPubkey,
                            recipientPubkey = recipientHexPubkey,
                            giftWrapRecipient = ownHexPubkey,
                            rumor = rumor,
                        ) ?: throw Exception("Your signer could not seal your own copy")
                    }
                    DMCrypto.NONE -> throw Exception(
                        dmUnavailableReason() ?: "No key for this account on this device",
                    )
                    DMCrypto.LOCAL -> {
                        val privkey = resolvePrivateKey() ?: throw Exception("No private key")

                        // Create gift wraps concurrently
                        val recipientWrap = async {
                            NIP17Service.createGiftWrappedDM(
                                content = content,
                                senderSecretKey = privkey,
                                senderPubkey = ownHexPubkey,
                                recipientPubkey = recipientHexPubkey,
                                rumor = rumor,
                            )
                        }
                        val selfWrap = async {
                            NIP17Service.createGiftWrappedDM(
                                content = content,
                                senderSecretKey = privkey,
                                senderPubkey = ownHexPubkey,
                                recipientPubkey = recipientHexPubkey,
                                giftWrapRecipient = ownHexPubkey,
                                rumor = rumor,
                            )
                        }

                        recipientEvent = recipientWrap.await() ?: throw Exception("Failed to create recipient wrap")
                        selfEvent = selfWrap.await() ?: throw Exception("Failed to create self wrap")
                    }
                }

                requireStillSending(generation, account)

                // Find where the recipient reads before anything goes out (this
                // can wait seconds for their relay list): a message with nowhere
                // to go must not leave only your own copy behind, looking sent.
                val recipientRelays = fetchRecipientDMRelays(recipientHexPubkey)
                if (recipientRelays.isEmpty()) throw Exception("Couldn't find a relay to reach them.")
                requireStillSending(generation, account)
                publishing = true

                // Pre-mark our own self-copy gift wrap as seen. It is addressed to
                // us (kind 1059, #p = self) so it echoes back through every DM
                // subscription; without this it would be decrypted again — a wasted
                // Amber round-trip per sent message for a message we already hold
                // optimistically. (Pattern borrowed from dark-wisp markGiftWrapSeen.)
                runCatching {
                    json.parseToJsonElement(selfEvent).jsonObject["id"]
                        ?.jsonPrimitive?.contentOrNull
                }.getOrNull()?.let {
                    markOwnSelfWrap(cacheKey, recipientHexPubkey, optimisticId, it)
                }

                // Their relays first; your own copy (the vault, and your DM inbox
                // list, which every device reads from) only once one of theirs took
                // it. The bubble says "Sending…" meanwhile (dm/DMDelivery.kt).
                scope.launch {
                    deliverNIP17(cacheKey, recipientHexPubkey, optimisticId, recipientEvent, selfEvent, recipientRelays, ownHexPubkey)
                }
            } catch (e: CancellationException) {
                if (!publishing) takeBackOptimisticSend(cacheKey, recipientHexPubkey, optimisticId)
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "NIP-17 send failed: ${e.message}")
                if (!publishing) {
                    // Nothing went out: take back the optimistic bubble, from
                    // the old account's saved inbox if the account changed.
                    takeBackOptimisticSend(cacheKey, recipientHexPubkey, optimisticId)
                    throw e
                }
                setSendState(cacheKey, recipientHexPubkey, optimisticId, DMSendState.FAILED, e.message ?: "It didn't go out.")
            }
        }
    }

    internal suspend fun DMService.sendNIP04DM(content: String, recipientHexPubkey: String, account: String) {
        val generation = switchGeneration
        requireStillSending(generation, account)
        val cacheKey = loadedCacheKey

        withContext(Dispatchers.IO) {
            var publishing = false
            var publishedId: String? = null
            try {
                val encrypted = when (dmCryptoMode()) {
                    DMCrypto.AMBER -> amberSignerService.nip04Encrypt(content, recipientHexPubkey)
                        ?: throw Exception("Amber encryption failed")
                    DMCrypto.BUNKER -> {
                        if (!ensureDmBunkerConnected(nostrService.activeHexPubkey)) {
                            throw Exception("Your signer is not reachable")
                        }
                        NIP46Service.nip04Encrypt(recipientHexPubkey, content)
                            ?: throw Exception("Your signer could not encrypt this message")
                    }
                    DMCrypto.NONE -> throw Exception(
                        dmUnavailableReason() ?: "No key for this account on this device",
                    )
                    DMCrypto.LOCAL -> {
                        val privkey = resolvePrivateKey() ?: throw Exception("No private key")
                        NIP04Service.encrypt(content, recipientHexPubkey, privkey)
                            ?: throw Exception("Encryption failed")
                    }
                }

                val tags = listOf(listOf("p", recipientHexPubkey))
                // Use the async, signing-mode-aware path so NIP-04 sends work under
                // Amber / NIP-46 (the sync signEvent only handles a local key).
                val event = nostrService.signEventAsync(kind = 4, content = encrypted, tags = tags)
                    ?: throw Exception("Signing failed")

                requireStillSending(generation, account)
                publishing = true
                publishedId = event.id

                // Optimistic UI
                val message = DMMessage(
                    id = event.id,
                    content = content,
                    timestamp = event.createdAt,
                    senderPubkey = event.pubkey,
                    isFromMe = true,
                    isNIP04 = true,
                    sendState = DMSendState.SENDING,
                    resendText = content,
                )
                withContext(Dispatchers.Main.immediate) {
                    addMessageToConversation(recipientHexPubkey, message)
                }

                // Their relays first; the vault and your own relays (a kind 4 has
                // no self-copy, so your other devices read it there) once one of
                // theirs took it (dm/DMDelivery.kt).
                val eventJson = serializeEvent(event)
                val recipientRelays = fetchRecipientDMRelays(recipientHexPubkey, nip17 = false)
                val ownRelays = fetchRecipientDMRelays(account, check = false)
                requireStillSending(generation, account)
                scope.launch {
                    deliverNIP04(cacheKey, recipientHexPubkey, event.id, eventJson, recipientRelays, ownRelays, account)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.e(TAG, "NIP-04 send failed: ${e.message}")
                if (!publishing) throw e
                setSendState(cacheKey, recipientHexPubkey, publishedId ?: return@withContext, DMSendState.FAILED, e.message ?: "It didn't go out.")
            }
        }
    }
