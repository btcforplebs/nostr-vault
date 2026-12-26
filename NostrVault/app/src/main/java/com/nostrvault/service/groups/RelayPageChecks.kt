package com.nostrvault.service.groups

import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.groups.GroupVoice
import com.nostrvault.data.model.groups.RelayFeed
import com.nostrvault.data.model.groups.RelayPageAnswer
import com.nostrvault.data.model.groups.RelayPageInfo
import com.nostrvault.data.model.groups.RelayService
import com.nostrvault.data.model.groups.RelayServiceRules
import com.nostrvault.data.remote.RelayConnection
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.fips.FipsUrl
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.util.UrlSafety
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit

/**
 * Finds out what a relay runs, for its page (GroupRelayScreen), once a day
 * ([RelayPageStore]) and only when someone opens that page. Plain requests: no
 * sign-in, no cookies, no redirect followed, and never to a blocked relay,
 * this phone, the local network or a `.fips` address. The rules are
 * [RelayServiceRules]. Apple twin: Services/Groups/RelayPageChecks.swift.
 */
internal class RelayPageChecks(
    private val ask: suspend (Ask) -> RelayServiceRules.Answer? = ::fetch,
    private val readers: suspend (String) -> Said? = ::readFeed,
) {
    data class Ask(val url: String, val method: String = "GET", val accept: String? = null, val max: Int = 4096, val seconds: Long = 8)

    /** [complete]: every check got some answer. Without that, it is asked again next time. */
    data class Result(val answer: RelayPageAnswer, val complete: Boolean)

    /** What a feed said about who may read it; [readers] null: nothing we know. */
    data class Said(val readers: RelayFeed.Readers?)

    private class Verdicts { @Volatile var complete = true }

    /** The info page (NIP-11) of the relay at [relayUrl], and whether anyone answered. */
    suspend fun info(relayUrl: String): Pair<RelayPageInfo?, Boolean> {
        val url = if (relayUrl.startsWith("wss://")) "https://" + relayUrl.removePrefix("wss://") else return null to false
        val answer = ask(Ask(url, accept = "application/nostr+json", max = INFO_MAX)) ?: return null to false
        return (if (answer.status == 200) RelayPageInfo.of(answer.body) else null) to true
    }

    /** [onFound]: everything but who may read the feeds, which takes a socket each. */
    suspend fun run(relayUrl: String, info: RelayPageInfo, onFound: (RelayPageAnswer) -> Unit = {}): Result = coroutineScope {
        val seen = Verdicts()
        /** A check's yes or no; no answer is a no for now, and asked again. */
        suspend fun yes(ask: Ask, rule: (RelayServiceRules.Answer) -> Boolean): Boolean {
            val answer = ask(ask)
            if (answer == null) seen.complete = false
            return answer != null && rule(answer)
        }
        val voice = async {
            val url = if (29 in info.nips) GroupVoice.probeUrl(GroupRef(relayUrl, "")) else null
            url != null && yes(Ask(url), RelayServiceRules::hostsVoice)
        }
        val base = RelayServiceRules.httpBase(relayUrl)
        if (!info.isPyramid || base == null) {
            val found = RelayServiceRules.listed(info, emptyList()) + listOfNotNull(RelayService.VOICE.takeIf { voice.await() })
            return@coroutineScope Result(RelayPageAnswer(found.sorted()), seen.complete)
        }
        // The front page carries the menu; it can be big (Pyramid's lists every member).
        val front = async { ask(Ask("$base/", accept = "text/html", max = 2_000_000, seconds = 15)) }
        val files = async { yes(Ask("$base/upload", method = "HEAD"), RelayServiceRules::storesFiles) }
        val sites = async { yes(Ask("$base/nsite/caddy/ask"), RelayServiceRules::answersSites) }
        val siteList = async { yes(Ask("$base/nsite/", max = 1_000_000), RelayServiceRules::listsSites) }
        val streaming = async { yes(Ask(base + RelayServiceRules.NOBODYS_STREAM), RelayServiceRules::streams) }

        val page = front.await()
        if (page?.status != 200) seen.complete = false
        val menu = page?.let { RelayServiceRules.menu(it.body) }.orEmpty()
        val feeds = RelayServiceRules.feedCandidates(menu).map { feed ->
            async {
                val (its, answered) = info(relayUrl + feed.path)
                if (!answered) seen.complete = false
                RelayServiceRules.confirmed(feed, its, info)
            }
        }
        val services = RelayServiceRules.listed(info, menu).toMutableList()
        if (voice.await()) services += RelayService.VOICE
        if (files.await()) services += RelayService.FILES
        if (sites.await() and siteList.await()) services += RelayService.WEBSITES
        if (streaming.await()) services += RelayService.STREAMING
        val found = RelayPageAnswer(services.sorted(), feeds.awaitAll().filterNotNull())
        onFound(found)
        // One at a time: sockets in a burst wait behind the app's own dials, and can get the relay to hold us off.
        // When one gets no answer the rest aren't tried now.
        val said = ArrayList<RelayFeed>()
        for (feed in found.feeds) {
            val its = readers(feed.address(relayUrl)) ?: break
            said += feed.copy(readers = its.readers)
        }
        if (said.size < found.feeds.size) seen.complete = false
        Result(found.copy(feeds = said + found.feeds.drop(said.size)), seen.complete)
    }

    /** Whether [stream] plays right now. */
    suspend fun plays(stream: LiveStream): Boolean = stream.streamingUrl?.let { ask(Ask(it)) }?.let(RelayServiceRules::plays) == true

    companion object {
        private const val INFO_MAX = 256 * 1024

        /** Whether the relay may be asked at all. Its name is looked up last: a public name can point at a private address. */
        suspend fun allows(relayUrl: String): Boolean {
            if (!RelayMatrix.isPublicRelay(relayUrl) || RelayBlocklist.isBlocked(relayUrl)) return false
            val host = FipsUrl.hostOf(relayUrl) ?: return false
            if (FipsUrl.isFipsHost(host)) return false
            return withContext(Dispatchers.IO) { !UrlSafety.isBlockedHost(host) }
        }

        /** Looks a name up once and connects only to a public address; a `.fips` name never reaches DNS. */
        private object PublicDns : Dns {
            private val checked = UrlSafety.CheckedDns()
            override fun lookup(hostname: String) =
                if (FipsUrl.isFipsHost(hostname)) throw UnknownHostException("Refused: $hostname is a mesh name") else checked.lookup(hostname)
        }

        /** Its own client: OkHttp keeps no cookies unless given a jar, and this one follows no redirects. */
        private val http: OkHttpClient by lazy {
            OkHttpClient.Builder().dns(PublicDns).followRedirects(false).followSslRedirects(false)
                .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor()).build()
        }

        /** One request; at most [Ask.max] bytes of the body are read, the rest is dropped. Null when nobody answered. */
        private suspend fun fetch(ask: Ask): RelayServiceRules.Answer? = withContext(Dispatchers.IO) {
            val request = runCatching {
                Request.Builder().url(ask.url).method(ask.method, null).header("User-Agent", WebSocketClient.RELAY_USER_AGENT)
                    .apply { ask.accept?.let { header("Accept", it) } }.build()
            }.getOrNull() ?: return@withContext null
            val call = http.newBuilder().callTimeout(ask.seconds, TimeUnit.SECONDS).build().newCall(request)
            val read = {
                call.execute().use { response ->
                    val source = response.body?.source()
                    source?.request(ask.max.toLong())
                    val bytes = source?.buffer?.let { it.readByteArray(minOf(it.size, ask.max.toLong())) } ?: ByteArray(0)
                    RelayServiceRules.Answer(response.code, response.headers.associate { it.first.lowercase() to it.second }, bytes.decodeToString())
                }
            }
            try { runInterruptible { read() } } catch (e: java.io.IOException) { null }
        }

        /** Who may read the feed at [address]: one read, without signing in (a relay that wants a sign-in is told nothing). Null: no answer. */
        private suspend fun readFeed(address: String): Said? = coroutineScope {
            val scope = CoroutineScope(coroutineContext + Job(coroutineContext[Job]) + Dispatchers.IO)
            val client: RelayConnection = WebSocketClient(address, scope, autoReconnect = false, answersAuth = false)
            try {
                withTimeoutOrNull(10_000) {
                    val answer = async(start = CoroutineStart.UNDISPATCHED) { client.messages.first { it.startsWith("[\"EOSE\"") || it.startsWith("[\"CLOSED\"") } }
                    scope.launch {
                        client.connectionState.first { it == WebSocketClient.ConnectionState.CONNECTED }
                        client.send("""["REQ","rf",{"kinds":[1],"limit":1}]""")
                    }
                    client.connect()
                    val frame = answer.await()
                    val why = if (frame.startsWith("[\"EOSE\"")) null
                    else runCatching { ((Json.parseToJsonElement(frame) as? JsonArray)?.getOrNull(2) as? JsonPrimitive)?.content }.getOrNull().orEmpty()
                    Said(RelayServiceRules.readers(why))
                }
            } finally {
                client.disconnect()
                scope.cancel()
            }
        }
    }
}
