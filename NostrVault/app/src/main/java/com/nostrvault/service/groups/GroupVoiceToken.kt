package com.nostrvault.service.groups

import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupVoice
import com.nostrvault.data.model.groups.GroupWireEvent
import com.nostrvault.relay.HavenBridge
import com.nostrvault.service.EventPublisher
import com.nostrvault.service.NostrService
import com.nostrvault.service.isReadOnlyAccount
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

/**
 * Gets a LiveKit pass for a group's voice room from the group's own relay
 * (NIP-29 AV spaces): signs a NIP-98 kind 27235 as the account (its key, its
 * bunker or Amber; never the mesh key, checked by [GroupVoice.checkAuth]
 * before anything is sent), GETs the relay's well-known token URL, and reads
 * the answer. Group audio G4. Apple twin: the token part of
 * Services/Groups/GroupVoiceService.swift (G2).
 */
class GroupVoiceToken(
    private val nostrService: NostrService?,
    private val http: OkHttpClient = defaultClient,
) {
    sealed class Outcome {
        data class Ok(val credentials: GroupVoice.Credentials) : Outcome()
        data class Failed(val reason: String) : Outcome()
    }

    /** Seams for tests: the signer returns the signed event's JSON. */
    internal var sign: suspend (account: String, tags: List<List<String>>) -> String? = ::signWithNostr
    internal var verify: (String) -> Boolean = { HavenBridge.verifyEvent(it) }
    internal var nowSeconds: () -> Long = { System.currentTimeMillis() / 1000 }

    suspend fun fetch(ref: GroupRef, account: String, allowLoopbackWs: Boolean): Outcome {
        if (account.isEmpty()) return Outcome.Failed(NO_ACCOUNT)
        val url = GroupVoice.tokenUrl(ref) ?: return Outcome.Failed(BAD_GROUP)
        val json = try {
            sign(account, GroupVoice.authTags(url))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            GroupService.log("voice auth not signed: ${e.message}")
            null
        } ?: return Outcome.Failed(NOT_SIGNED)
        val obj = runCatching { Json.parseToJsonElement(json) as? JsonObject }.getOrNull() ?: return Outcome.Failed(NOT_SIGNED)
        val event = GroupWireEvent.fromJson(obj) ?: return Outcome.Failed(NOT_SIGNED)
        if (!verify(json)) return Outcome.Failed(NOT_SIGNED)
        GroupVoice.checkAuth(event, account, url, nowSeconds())?.let { refusal ->
            GroupService.log("voice auth refused before sending: $refusal")
            return Outcome.Failed(NOT_SIGNED)
        }
        val request = Request.Builder().url(url).get()
            .header("Authorization", GroupVoice.authorizationHeader(json))
            .header("Accept", "application/json")
            .build()
        val (status, body) = try {
            withContext(Dispatchers.IO) {
                http.newCall(request).execute().use { response ->
                    // Read at most MAX_BODY bytes: a hostile relay can't make us buffer a huge page.
                    val source = response.body?.source()
                    val text = if (source == null) "" else {
                        source.request(MAX_BODY)
                        val buffer = source.buffer
                        buffer.readUtf8(minOf(buffer.size, MAX_BODY))
                    }
                    response.code to text
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            GroupService.log("voice token GET failed: ${e.message}")
            return Outcome.Failed(unreachable(ref))
        }
        return when (val r = GroupVoice.credentials(status, body, account, allowLoopbackWs)) {
            is GroupVoice.TokenResult.Ok -> Outcome.Ok(r.credentials)
            is GroupVoice.TokenResult.Failed -> Outcome.Failed(words(r.error, ref))
        }
    }

    private suspend fun signWithNostr(account: String, tags: List<List<String>>): String? {
        val ns = nostrService ?: return null
        if (ns.isReadOnlyAccount()) return null
        val lock = ns.lockPostingAccount()
        if (lock.hex != account) return null
        val event = ns.signEventAsync(kind = GroupVoice.AUTH_KIND, content = "", tags = tags, lockedTo = lock) ?: return null
        ns.requireStillPostingAs(lock, event.pubkey)
        return EventPublisher.serializeSignedEvent(event)
    }

    companion object {
        private const val MAX_BODY = 64L * 1024
        const val NO_ACCOUNT = "Sign in to join a voice room."
        const val BAD_GROUP = "This group's address can't have a voice room."
        const val NOT_SIGNED = "Not signed, so the relay can't let you in."

        fun unreachable(ref: GroupRef) = "Can't reach ${ref.host} for the voice room."

        fun words(error: GroupVoice.TokenError, ref: GroupRef): String = when (error) {
            is GroupVoice.TokenError.Refused -> error.reason
            is GroupVoice.TokenError.AuthRejected -> "${ref.host} didn't take the sign-in: ${error.reason}"
            GroupVoice.TokenError.NoGroup -> "${ref.host} doesn't know this group."
            GroupVoice.TokenError.BadResponse -> "${ref.host} answered, but not with a voice room pass."
            is GroupVoice.TokenError.Server -> "${ref.host} had a problem (${error.status})."
        }

        private val defaultClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(10, TimeUnit.SECONDS)
                .callTimeout(15, TimeUnit.SECONDS)
                .followRedirects(false)
                .build()
        }
    }
}
