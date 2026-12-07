package com.nostrvault.data.model.groups

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.putJsonArray
import java.util.Base64

/**
 * NIP-29 "Live audio/video (AV) spaces" (29.md): a group whose relay-signed
 * 39000 has a `livekit` tag has a voice room, the relay lists who is in it in
 * a relay-signed 39004, and a member gets a LiveKit token from the group's own
 * relay with a NIP-98 (kind 27235) GET. Group audio G4, model part
 * (RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3): no socket, no LiveKit SDK.
 * Matches pyramid (groups/livekit.go) and Nostrord (LiveKitTokenClient.kt).
 * Pure, so JVM tests run it. Apple twin: Models/Groups/GroupVoice.swift (G1).
 */

/** What a group's 39000 says about its voice room. */
data class GroupVoiceSupport(
    /** The group has a LiveKit room (`livekit` tag). */
    val hasRoom: Boolean,
    /** The group's `supported_kinds`, null when the tag is absent (every kind). */
    val supportedKinds: List<Int>?,
) {
    /** A present but empty `supported_kinds`: a voice room with no text chat. */
    val isVoiceOnly: Boolean get() = supportedKinds?.isEmpty() == true
}

object GroupVoice {
    /** The relay's list of who is live in a group's voice room. */
    const val PARTICIPANTS_KIND = 39004
    /** The NIP-98 HTTP auth kind. */
    const val AUTH_KIND = 27235
    /** pyramid refuses an auth event more than 60 s from its clock. */
    const val AUTH_WINDOW_SECONDS = 60L

    // ── Relay events (relay-signed only) ────────────────────────────────

    /**
     * Whether the relay's own key signed [event]. [relayKey] is what
     * GroupService learned from NIP-11: null = not known yet (wait), "" = the
     * relay gives no key (never trusted), else the key.
     */
    fun signedByRelay(event: GroupWireEvent, relayKey: String?): Boolean =
        !relayKey.isNullOrEmpty() && event.pubkey == relayKey.lowercase()

    /**
     * The voice room of [ref]'s group from its 39000. Null unless the relay's
     * own key signed it and its `d` is the group id: a 39000 from anyone else
     * could put a fake Join bar on a group.
     */
    fun support(event: GroupWireEvent, ref: GroupRef, relayKey: String?): GroupVoiceSupport? {
        if (event.kind != GroupKinds.METADATA || event.firstTagValue("d") != ref.groupId) return null
        if (!signedByRelay(event, relayKey)) return null
        val hasRoom = event.tags.any { it.firstOrNull() == "livekit" }
        val kinds = event.tags.firstOrNull { it.firstOrNull() == "supported_kinds" }
            ?.drop(1)?.mapNotNull { it.trim().toIntOrNull() }
        return GroupVoiceSupport(hasRoom, kinds)
    }

    /**
     * Who is live in [ref]'s room from its 39004: lowercase 64-hex pubkeys,
     * each once, in the relay's order. Zero `participant` tags is an empty
     * room. Null unless the relay's own key signed it and its `d` is the group id.
     */
    fun participants(event: GroupWireEvent, ref: GroupRef, relayKey: String?): List<String>? {
        if (event.kind != PARTICIPANTS_KIND || event.firstTagValue("d") != ref.groupId) return null
        if (!signedByRelay(event, relayKey)) return null
        val seen = HashSet<String>()
        return event.tags.filter { it.size >= 2 && it[0] == "participant" }
            .map { it[1].lowercase() }
            .filter { GroupWireEvent.isHex64(it) && seen.add(it) }
    }

    /** The live 39004 of [ref]'s group (it carries `d`, not `h`). */
    fun participantsFilter(ref: GroupRef): JsonObject = buildJsonObject {
        putJsonArray("kinds") { add(JsonPrimitive(PARTICIPANTS_KIND)) }
        putJsonArray("#d") { add(JsonPrimitive(ref.groupId)) }
    }

    /**
     * The pubkey of a LiveKit participant: the first 64 characters of its
     * identity (the relay appends a random suffix, so one person can join
     * twice). Null when they are not 64 hex.
     */
    fun pubkeyFromIdentity(identity: String): String? =
        identity.take(64).lowercase().takeIf { GroupWireEvent.isHex64(it) }

    /** A voice room pulls only audio: a video or screen track someone publishes is never subscribed. */
    fun subscribes(kind: io.livekit.android.room.track.Track.Kind): Boolean =
        kind == io.livekit.android.room.track.Track.Kind.AUDIO

    /**
     * The voice room foreground service's type: `microphone` only while the
     * mic is on (a full pass, unmuted, permission granted); `mediaPlayback`
     * while muted or listening only, so the app doesn't claim the microphone
     * it isn't using.
     */
    fun foregroundUsesMicrophone(canPublish: Boolean, muted: Boolean, micAllowed: Boolean): Boolean =
        canPublish && !muted && micAllowed

    // ── Token endpoint URLs ──────────────────────────────────────────────

    /**
     * `https://<relay host>/.well-known/nip29/livekit`: 2xx when the relay
     * hosts voice rooms. The well-known path is at the host root, whatever
     * path the relay's websocket uses.
     */
    fun probeUrl(ref: GroupRef): String? = httpBase(ref.relayUrl)?.let { "$it/.well-known/nip29/livekit" }

    /**
     * `https://<relay host>/.well-known/nip29/livekit/<group-id>`. This exact
     * string is the auth event's `u`: pyramid compares it byte for byte.
     */
    fun tokenUrl(ref: GroupRef): String? {
        if (!GroupRef.isValidId(ref.groupId)) return null
        return httpBase(ref.relayUrl)?.let { "$it/.well-known/nip29/livekit/${ref.groupId}" }
    }

    /** `wss://` → `https://`; `ws://` (debug loopback relay only) → `http://`. */
    private fun httpBase(relayUrl: String): String? {
        val uri = runCatching { java.net.URI(relayUrl.trim()) }.getOrNull() ?: return null
        val scheme = when (uri.scheme?.lowercase()) {
            "wss" -> "https"
            "ws" -> "http"
            else -> return null
        }
        val host = uri.host?.trim('[', ']')?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        val hostPart = if (host.contains(':')) "[$host]" else host
        val port = if (uri.port != -1) ":${uri.port}" else ""
        return "$scheme://$hostPart$port"
    }

    /**
     * Whether the probe's answer means the relay hosts rooms: a 2xx that isn't
     * an HTML page (catch-all landing pages answer 200 to every path;
     * relay29.notoshi.win does).
     */
    fun probeSupportsRooms(status: Int, contentType: String?): Boolean {
        if (status !in 200..299) return false
        return contentType?.lowercase()?.contains("text/html") != true
    }

    // ── NIP-98 request ───────────────────────────────────────────────────

    /** The tags of the kind 27235 auth event for [url]. */
    fun authTags(url: String): List<List<String>> = listOf(listOf("u", url), listOf("method", "GET"))

    /** The `Authorization` header value for a signed auth event's JSON. */
    fun authorizationHeader(signedEventJson: String): String =
        "Nostr " + Base64.getEncoder().encodeToString(signedEventJson.toByteArray(Charsets.UTF_8))

    /** Why a signed auth event must not be sent. */
    enum class AuthRefusal {
        WRONG_KIND,
        /**
         * Signed by a key other than the account's: the mesh key, or another
         * account. A voice room is joined as the person, never as a device
         * (the mesh key would also tie the device to the room).
         */
        WRONG_SIGNER,
        WRONG_URL,
        STALE,
    }

    /**
     * Checks a signed auth event before it leaves the app: kind 27235, signed
     * by [account] (the account key, its bunker or Amber), `u` = [url],
     * `method` GET, and inside pyramid's ±60 s window. Null = OK to send.
     */
    fun checkAuth(event: GroupWireEvent, account: String, url: String, nowSeconds: Long): AuthRefusal? {
        if (event.kind != AUTH_KIND) return AuthRefusal.WRONG_KIND
        val me = account.lowercase()
        if (!GroupWireEvent.isHex64(me) || event.pubkey != me) return AuthRefusal.WRONG_SIGNER
        if (event.firstTagValue("u") != url || event.firstTagValue("method")?.uppercase() != "GET") return AuthRefusal.WRONG_URL
        if (kotlin.math.abs(event.createdAt - nowSeconds) > AUTH_WINDOW_SECONDS) return AuthRefusal.STALE
        return null
    }

    // ── Token response ───────────────────────────────────────────────────

    /** What the relay handed out: where the room is and the pass to it. */
    data class Credentials(
        /** The LiveKit server, `wss://`. */
        val serverUrl: String,
        val token: String,
        /** The token's identity (JWT `sub`): the account's pubkey + a suffix. */
        val identity: String,
        /**
         * false: a listen-only pass (pyramid gives one to a non-member of a
         * public group). LiveKit's default when the grant omits it is true.
         */
        val canPublish: Boolean,
    )

    sealed class TokenError {
        /** 403: not allowed in (a private group you aren't in, or no room). The relay's words, cleaned. */
        data class Refused(val reason: String) : TokenError()
        /** 404: the relay doesn't know the group. */
        object NoGroup : TokenError() { override fun toString() = "NoGroup" }
        /** 401: the relay didn't take the sign-in. */
        data class AuthRejected(val reason: String) : TokenError()
        /** 200 but not a usable pass: no token, an unsafe server, or a JWT that isn't ours. */
        object BadResponse : TokenError() { override fun toString() = "BadResponse" }
        data class Server(val status: Int) : TokenError()
    }

    sealed class TokenResult {
        data class Ok(val credentials: Credentials) : TokenResult()
        data class Failed(val error: TokenError) : TokenResult()
    }

    private val json = Json { ignoreUnknownKeys = true; isLenient = false }

    /**
     * Reads the token endpoint's answer. Both field spellings are taken:
     * pyramid's `server_url`/`participant_token` and `url`/`serverUrl`/`token`
     * (Nostrord's `parseCredentials`). The JWT's `sub` must start with
     * [account]: a pass for anyone else is refused, not used.
     */
    fun credentials(status: Int, body: String, account: String, allowLoopbackWs: Boolean = false): TokenResult {
        when (status) {
            in 200..299 -> Unit
            401 -> return TokenResult.Failed(TokenError.AuthRejected(reason(body)))
            403 -> return TokenResult.Failed(TokenError.Refused(reason(body)))
            404 -> return TokenResult.Failed(TokenError.NoGroup)
            else -> return TokenResult.Failed(TokenError.Server(status))
        }
        val bad = TokenResult.Failed(TokenError.BadResponse)
        val obj = runCatching { json.parseToJsonElement(body) as? JsonObject }.getOrNull() ?: return bad
        val token = firstString(obj, listOf("participant_token", "token")) ?: return bad
        val rawServer = firstString(obj, listOf("server_url", "serverUrl", "url")) ?: return bad
        val server = serverUrl(rawServer, allowLoopbackWs) ?: return bad
        val claims = jwtClaims(token) ?: return bad
        val identity = (claims["sub"] as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return bad
        if (pubkeyFromIdentity(identity) != account.lowercase()) return bad
        val grant = claims["video"] as? JsonObject
        val canPublish = (grant?.get("canPublish") as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull ?: true
        return TokenResult.Ok(Credentials(server, token, identity, canPublish))
    }

    private fun firstString(obj: JsonObject, keys: List<String>): String? = keys.firstNotNullOfOrNull { key ->
        (obj[key] as? JsonPrimitive)?.takeIf { it.isString }?.content?.trim()?.takeIf { it.isNotEmpty() }
    }

    /**
     * LiveKit takes `wss://` or `https://`; either becomes `wss://` and must
     * pass the same refusals as a group relay (no mesh, no loopback, no ws).
     */
    fun serverUrl(raw: String, allowLoopbackWs: Boolean = false): String? {
        var value = raw.trim()
        if (value.lowercase().startsWith("https://")) value = "wss://" + value.substring("https://".length)
        return (GroupRef.normalizeRelay(value, allowLoopbackWs) as? GroupRef.Companion.Relay.Ok)?.url
    }

    /**
     * The payload of a JWT (`header.payload.signature`, base64url). The
     * signature is LiveKit's to check; the app only reads `sub` and grants.
     */
    fun jwtClaims(token: String): JsonObject? {
        val parts = token.split('.')
        if (parts.size != 3) return null
        val bytes = runCatching { Base64.getUrlDecoder().decode(parts[1].trimEnd('=')) }.getOrNull() ?: return null
        return runCatching { json.parseToJsonElement(String(bytes, Charsets.UTF_8)) as? JsonObject }.getOrNull()
    }

    /**
     * A refusal body as a person reads it: plain text (pyramid sends "not
     * allowed to access livekit for this group"), never an HTML page.
     */
    private fun reason(body: String): String {
        val text = body.take(400)
        val lower = text.lowercase()
        if (lower.contains("<html") || lower.contains("<!doctype")) return GroupFrames.reason("")
        return GroupFrames.reason(text.take(200))
    }
}
