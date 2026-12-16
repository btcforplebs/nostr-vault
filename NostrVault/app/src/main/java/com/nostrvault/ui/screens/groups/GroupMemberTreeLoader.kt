package com.nostrvault.ui.screens.groups

import com.nostrvault.data.model.groups.GroupMemberTree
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
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Asks a group's relay who invited whom ([GroupMemberTree]): one NIP-86
 * `listallowedpubkeys`, an HTTP POST signed as the account with a NIP-98 kind
 * 27235 that names only this URL, POST and this body. It only reads. One
 * answer per relay and account is kept for a minute, so reopening group info
 * doesn't sign again. Apple twin: Models/Groups/RelayMemberTreeLoader.swift.
 */
class GroupMemberTreeLoader(
    private val nostrService: NostrService?,
    private val http: OkHttpClient = defaultClient,
) {
    /** What group info does with this account: read at once, wait for a tap (Amber, a bunker), or stay flat. */
    enum class Mode { AUTO, ASK, NONE }

    /** Seams for tests: the signer returns the signed event's JSON. */
    internal var sign: suspend (account: String, tags: List<List<String>>) -> String? = ::signWithNostr
    internal var verify: (String) -> Boolean = { HavenBridge.verifyEvent(it) }
    internal var nowMillis: () -> Long = { System.currentTimeMillis() }
    internal var signingMode: () -> String = { nostrService?.configStore?.config?.value?.activeSigningMode() ?: "" }
    internal var readOnly: () -> Boolean = { nostrService?.isReadOnlyAccount() != false }

    private data class Kept(val at: Long, val inviters: Map<String, List<String>>)
    private val cache = ConcurrentHashMap<String, Kept>()

    fun mode(canSign: Boolean): Mode = when {
        !canSign || readOnly() -> Mode.NONE
        // A signer app or bunker would ask each time, so the read waits for a tap (web: GroupMemberTree.jsx).
        signingMode() == "amber" || signingMode() == "nip46" -> Mode.ASK
        else -> Mode.AUTO
    }

    /** A kept answer still fresh enough to show without signing. */
    fun cached(account: String, relay: String): Map<String, List<String>>? =
        cache["$account|$relay"]?.takeIf { nowMillis() - it.at < KEEP_MS }?.inviters

    /** Each member's inviters, or null (can't sign, refused, no answer, not pyramid): the caller shows a flat list. */
    suspend fun inviters(relay: String, account: String): Map<String, List<String>>? {
        if (!GroupWireEvent.isHex64(account)) return null
        cached(account, relay)?.let { return it }
        log("asking $relay")
        val url = GroupMemberTree.managementUrl(relay) ?: return null
        val json = try {
            sign(account, GroupMemberTree.authTags(url))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            log("not signed: ${e.message}")
            null
        } ?: return null.also { log("no signature") }
        val obj = runCatching { Json.parseToJsonElement(json) as? JsonObject }.getOrNull() ?: return null
        val event = GroupWireEvent.fromJson(obj) ?: return null
        if (event.kind != GroupVoice.AUTH_KIND || event.pubkey != account || event.firstTagValue("u") != url || !verify(json)) {
            return null.also { log("signed event refused before sending") }
        }
        val request = Request.Builder().url(url)
            // Bytes, not a String: OkHttp would add "; charset=utf-8", and pyramid then answers with its web page.
            .post(GroupMemberTree.LIST_BODY.toByteArray(Charsets.UTF_8).toRequestBody(GroupMemberTree.RPC_TYPE.toMediaType()))
            .header("Authorization", GroupVoice.authorizationHeader(json))
            .header("Accept", GroupMemberTree.RPC_TYPE)
            .build()
        val body = try {
            withContext(Dispatchers.IO) {
                http.newCall(request).execute().use { response ->
                    if (!response.isSuccessful) return@use null.also { log("$url answered ${response.code}") }
                    // Read at most MAX_BODY bytes: a hostile relay can't make us buffer a huge page.
                    val source = response.body?.source() ?: return@use null
                    source.request(MAX_BODY + 1)
                    if (source.buffer.size > MAX_BODY) return@use null
                    source.buffer.readUtf8()
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            log("$url not reached: ${e.message}")
            null
        } ?: return null
        val inviters = GroupMemberTree.invitersFromResponse(body) ?: return null.also { log("$url: not a member list") }
        cache["$account|$relay"] = Kept(nowMillis(), inviters)
        return inviters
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

    private fun log(msg: String) = com.nostrvault.service.groups.GroupService.log("member tree: $msg")

    companion object {
        const val KEEP_MS = 60_000L
        private const val MAX_BODY = 2L * 1024 * 1024

        private val defaultClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(10, TimeUnit.SECONDS)
                .callTimeout(10, TimeUnit.SECONDS)
                .followRedirects(false)
                .build()
        }
    }
}
