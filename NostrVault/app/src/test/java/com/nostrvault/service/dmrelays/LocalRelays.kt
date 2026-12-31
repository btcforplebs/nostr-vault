package com.nostrvault.service.dmrelays

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import java.net.InetAddress
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Relays on 127.0.0.1, one per `wss://` name, so nothing leaves this machine. A relay nobody set up answers a REQ with
 * nothing and refuses every message.
 */
internal class LocalRelays {
    class Relay {
        /** What it serves. */
        val events = CopyOnWriteArrayList<JsonObject>()
        @Volatile var accepts = false
        /** Takes the REQ and never answers it. */
        @Volatile var silent = false
        /** Runs as a REQ arrives, before the answer. */
        @Volatile var onAsk: () -> Unit = {}
        /** Runs as a message arrives, before the answer. */
        @Volatile var onMessage: () -> Unit = {}
        /** The kinds of each REQ. */
        val asked = CopyOnWriteArrayList<List<Int>>()
        /** The id of each message sent here, taken or not. */
        val got = CopyOnWriteArrayList<String>()
    }

    private val relays = ConcurrentHashMap<String, Relay>()
    private val server = MockWebServer()

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse =
                MockResponse().withWebSocketUpgrade(Socket(relay("wss://" + request.path!!.trim('/'))))
        }
        server.start(InetAddress.getByName("127.0.0.1"), 0)
    }

    fun relay(url: String): Relay = relays.getOrPut(key(url)) { Relay() }

    /** Where [url] really is. */
    fun local(url: String): String = "ws://127.0.0.1:${server.port}/" + key(url)

    fun close() { runCatching { server.shutdown() } }

    /** Every REQ for a message relay list, on any relay. */
    fun listAsks(): Int = relays.values.sumOf { r -> r.asked.count { 10050 in it } }

    private fun key(url: String) = url.removePrefix("wss://").trimEnd('/')

    private inner class Socket(private val relay: Relay) : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            val frame = Json.parseToJsonElement(text).jsonArray
            when (frame[0].jsonPrimitive.content) {
                "REQ" -> {
                    val filter = frame[2].jsonObject
                    val kinds = filter["kinds"]?.jsonArray?.map { it.jsonPrimitive.content.toInt() }.orEmpty()
                    val authors = filter["authors"]?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()
                    relay.asked += kinds
                    relay.onAsk()
                    if (relay.silent) return
                    for (e in relay.events) {
                        if (e.getValue("kind").jsonPrimitive.content.toInt() in kinds && e.getValue("pubkey").jsonPrimitive.content in authors) {
                            webSocket.send("""["EVENT",${frame[1]},$e]""")
                        }
                    }
                    webSocket.send("""["EOSE",${frame[1]}]""")
                }
                "EVENT" -> {
                    val id = frame[1].jsonObject.getValue("id")
                    relay.got += id.jsonPrimitive.content
                    relay.onMessage()
                    webSocket.send("""["OK",$id,${relay.accepts},"${if (relay.accepts) "" else "blocked: test"}"]""")
                }
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }
    }
}
