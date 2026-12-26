package com.nostrvault.data.podcast

import com.nostrvault.fips.FipsHostGuard
import com.nostrvault.service.ImageHttp
import com.nostrvault.util.UrlSafety
import okhttp3.Dns
import okhttp3.OkHttpClient
import java.io.InputStream
import java.net.InetAddress
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit

/**
 * The client for what a stranger's note picks: a boost note's page, the feed
 * it names, a follow's feed ([PodcastFeedLoader] `publicOnly`), and Podcast
 * Index. The link-preview rule: the name is looked up once and refused if any
 * answer is internal (UrlSafety.CheckedDns), every hop must have connected to
 * a public address (UrlSafety.reachedPublicInterceptor), redirects
 * included. Apple twin: PeerCheckingDelegate + PrivateHostGuard.
 */
object BoostHttp {
    /** The phone's own name lookup. Only a test sets another. */
    @Volatile internal var resolve: (String) -> List<InetAddress> = { InetAddress.getAllByName(it).toList() }

    /** Every hop's name comes here, redirects included. A `.fips` one stops here: a lookup would tell the resolver the npub. */
    private val dns = object : Dns {
        private val checked = UrlSafety.CheckedDns { resolve(it) }
        override fun lookup(hostname: String): List<InetAddress> {
            if (FipsHostGuard.isFipsHost(hostname)) throw UnknownHostException("Refused: $hostname is a FIPS mesh name")
            return checked.lookup(hostname)
        }
    }

    val client: OkHttpClient by lazy {
        ImageHttp.root.newBuilder()
            .dns(dns)
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .callTimeout(30, TimeUnit.SECONDS)
            .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor())
            .build()
    }

    /** The whole body, or null past [limit] bytes (no length header can make it run away). */
    fun readCapped(input: InputStream, limit: Int): ByteArray? {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > limit) return null
        }
        return out.toByteArray()
    }

    /** The first [limit] bytes of [input] (or all of it, when shorter). */
    fun readPrefix(input: InputStream, limit: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(16 * 1024)
        while (out.size() < limit) {
            val n = input.read(buf, 0, minOf(buf.size, limit - out.size()))
            if (n < 0) break
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }
}
