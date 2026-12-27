package com.nostrvault.service

import com.nostrvault.relay.VerifiedEvents
import android.util.Log
import com.nostrvault.BuildConfig
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import com.nostrvault.service.DMService.Companion.TAG

    /**
     * @param fromExternal the event came from an outside relay, so it also has
     *   to be written into this device's own relay ([injectExternalDmIntoLocalRelay]).
     *   That happens before the seen check: a DM read back from the conversation
     *   cache is already "seen", and the old order meant such a DM could never
     *   be persisted into the relay at all.
     */
    internal suspend fun DMService.handleIncomingGiftWrap(
        eventObj: JsonObject,
        generation: Int,
        fromExternal: Boolean = false,
    ) {
        val eventId = eventObj["id"]?.jsonPrimitive?.contentOrNull ?: return
        if (switchGeneration != generation) return
        // Before any seen/queued claim or injection, so a forged copy carrying a
        // real event's id cannot shadow the real one. A relay can serve any event
        // under any author; NIP-04 has no MAC, so a re-IV'd copy of a real DM
        // decrypts to altered text. Only the signature ties it to its author.
        if (!VerifiedEvents.verify(eventObj)) return
        if (fromExternal) injectExternalDmIntoLocalRelay(eventObj, eventId, 1059)
        if (seenGiftWrapIds.contains(eventId)) { if (BuildConfig.DEBUG) Log.w(TAG, "DBG: giftwrap ${eventId.take(8)} skipped (already seen)"); return }

        // The key check comes BEFORE any seen claim: marking first meant a
        // watch-only or still-locked account recorded the wrap as handled and
        // nothing reprocessed it when the key arrived in the same session.
        when (dmCryptoMode()) {
            DMCrypto.NONE -> { warnNoDmKeyOnce(); return }
            // A signer: queue instead of decrypting now (see pendingDecryptQueue).
            DMCrypto.AMBER, DMCrypto.BUNKER -> { enqueuePendingDecrypt(eventObj, eventId, generation); return }
            DMCrypto.LOCAL -> Unit
        }

        if (!seenGiftWrapIds.add(eventId)) return
        // A retryable failure (signer unreachable) must give the id back, or a
        // reconnect that re-serves the wrap would skip it forever.
        if (!decryptGiftWrap(eventObj, eventId, generation)) seenGiftWrapIds.remove(eventId)
    }

    /**
     * Decrypts a kind-1059 gift wrap and folds it into the conversation list.
     * Caller has already claimed [eventId] in seenGiftWrapIds.
     * @return true if processed (decrypted, or definitively undecryptable data);
     *   false if the signer was unavailable for a silent decrypt (retryable), or
     *   the account changed: then nothing was recorded.
     */
    internal suspend fun DMService.decryptGiftWrap(eventObj: JsonObject, eventId: String, generation: Int): Boolean {
        if (!isInboxOf(generation)) return false
        return withContext(Dispatchers.IO) {
            try {
                val me = nostrService.activeHexPubkey
                val giftWrapContent = eventObj["content"]?.jsonPrimitive?.contentOrNull ?: return@withContext true
                val giftWrapPubkey = eventObj["pubkey"]?.jsonPrimitive?.contentOrNull ?: return@withContext true
                if (BuildConfig.DEBUG) Log.w(TAG, "DBG: giftwrap ${eventId.take(8)} decrypting (amber=${isAmberMode()})")

                val rumorJson = when (dmCryptoMode()) {
                    DMCrypto.AMBER -> when (
                        // Gift wrap → seal → rumor is TWO NIP-44 layers; Amber must
                        // decrypt both. silentOnly: a backlog drain must never fall back
                        // to an interactive Intent per message (floods the signer).
                        val r = NIP17Service.unwrapGiftWrappedDMWithAmber(
                            giftWrapContent, giftWrapPubkey, amberSignerService, silentOnly = true,
                        )
                    ) {
                        is GiftWrapUnwrap.Opened -> r.rumorJson
                        // Opened but not a DM for us: handled, so the drain moves on.
                        GiftWrapUnwrap.Dropped -> return@withContext true
                        GiftWrapUnwrap.SignerUnavailable -> {
                            if (BuildConfig.DEBUG) Log.w(TAG, "DBG: giftwrap ${eventId.take(8)} silent decrypt unavailable")
                            return@withContext false // signer can't silently decrypt → retryable
                        }
                    }
                    DMCrypto.BUNKER -> when (
                        // One bunker round trip at a time: a backlog of wraps must
                        // not open N concurrent RPCs to the same remote signer.
                        val r = bunkerDecryptMutex.withLock {
                            unwrapGiftWrappedDMWithBunker(giftWrapContent, giftWrapPubkey)
                        }
                    ) {
                        is GiftWrapUnwrap.Opened -> r.rumorJson
                        GiftWrapUnwrap.Dropped -> return@withContext true
                        GiftWrapUnwrap.SignerUnavailable -> {
                            if (BuildConfig.DEBUG) Log.w(TAG, "DBG: giftwrap ${eventId.take(8)} bunker decrypt unavailable")
                            return@withContext false // signer unreachable → retryable
                        }
                    }
                    DMCrypto.LOCAL -> {
                        val recipientPrivkey = resolvePrivateKey()
                            ?: return@withContext false // key went away mid-flight → retryable
                        NIP17Service.unwrapGiftWrappedDM(giftWrapContent, giftWrapPubkey, recipientPrivkey)
                            ?: run { if (BuildConfig.DEBUG) Log.w(TAG, "DBG: giftwrap ${eventId.take(8)} decrypt returned NULL"); return@withContext isInboxOf(generation) }
                    }
                    DMCrypto.NONE -> return@withContext false // no key here yet → retryable
                }

                // Opened, but for an account that isn't on screen any more.
                if (!isInboxOf(generation)) return@withContext false

                // Parse the rumor JSON to extract sender, content, timestamp, tags
                val rumorObj = json.parseToJsonElement(rumorJson).jsonObject
                val senderPubkey = rumorObj["pubkey"]?.jsonPrimitive?.contentOrNull ?: return@withContext true
                // Only kind 14/15 are bubbles (DMRumorKind): a sealed kind 7 reaction or any other
                // kind is not a message, so it must not show as one.
                val rumorKind = DMRumorKind.of(rumorObj["kind"]?.jsonPrimitive?.intOrNull)
                if (rumorKind == DMRumorKind.REACTION || rumorKind == DMRumorKind.DELETION) {
                    return@withContext receiveDMReaction(rumorObj, senderPubkey, me, generation)
                }
                if (!rumorKind.isBubble) return@withContext true
                // A kind 15 file message is kept as its link with what opens it (DMFile); one
                // that names no https file isn't a message.
                val content = if (rumorKind == DMRumorKind.FILE) {
                    DMFile.contentOf(rumorObj) ?: return@withContext true
                } else {
                    rumorObj["content"]?.jsonPrimitive?.contentOrNull ?: return@withContext true
                }
                val timestamp = rumorObj["created_at"]?.jsonPrimitive?.longOrNull ?: return@withContext true
                val rumorTags = rumorObj["tags"]?.jsonArray?.map { t ->
                    t.jsonArray.map { it.jsonPrimitive.contentOrNull ?: "" }
                } ?: emptyList()
                val isFromMe = senderPubkey == me

                // The conversation is everyone in it but you (DMRoom): the sender and every p. With one
                // other person that is still their pubkey; a message to several people is one room, so a
                // reply reaches all of them (groups plan §4). Yours names no one: not a message.
                val pTags = rumorTags.filter { it.size >= 2 && it[0] == "p" }.map { it[1] }
                if (isFromMe && pTags.isEmpty()) return@withContext true
                val counterparty = com.nostrvault.data.model.DMRoom.id(senderPubkey, pTags, me)

                val message = DMMessage(
                    id = eventId,
                    content = content,
                    timestamp = timestamp,
                    senderPubkey = senderPubkey,
                    isFromMe = isFromMe,
                    isNIP04 = false,
                    rumorId = com.nostrvault.util.NostrEventId.of(rumorObj),
                    replyTo = DMReply.parentId(rumorObj["kind"]?.jsonPrimitive?.intOrNull, rumorTags),
                    emoji = com.nostrvault.data.model.MessageEmoji.of(content, rumorTags),
                )

                recordOpened(counterparty, message)
                if (!mergeMessage(counterparty, message, generation)) return@withContext false
                onGiftWrapOpened?.invoke(eventId)
                true
            } catch (e: Exception) {
                Log.w(TAG, "Gift wrap unwrap failed: ${e.message}")
                true // bad data — don't requeue
            }
        }
    }

    /**
     * Heuristic: does [content] look like a NIP-44 v2 payload rather than human
     * text? NIP-44 v2 = base64( 0x02 || nonce(32) || ciphertext || mac(32) ), so a
     * valid decode whose first byte is 0x02 and whose length is at least the
     * minimum (1+32+32+32 = 97 bytes) is almost certainly leftover ciphertext from
     * the old single-decrypt NIP-17 bug — not a real message. Used only to purge
     * corrupted cached entries on load.
     */
    internal fun DMService.looksLikeNip44Ciphertext(content: String): Boolean {
        if (content.length < 130 || content.any { it.isWhitespace() }) return false
        return try {
            val raw = android.util.Base64.decode(content, android.util.Base64.DEFAULT)
            raw.size >= 97 && raw[0].toInt() == 0x02
        } catch (_: Exception) {
            false
        }
    }
