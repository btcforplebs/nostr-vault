package com.nostrvault.fips

import okhttp3.Call
import okhttp3.EventListener
import okhttp3.OkHttpClient

/**
 * Whether a request to a port other than 80 may have reached the site. There a GET may do something, so once sent it
 * is never repeated; one that never got a connection may be asked again (iOS/Mac: MeshOnceDoor, MeshPageRules.mayAskAgain).
 */
internal class SentOnce : EventListener() {
    @Volatile var sent = false
        private set

    // Before the first byte is written.
    override fun requestHeadersStart(call: Call) { sent = true }

    companion object {
        /** [client] telling [once], and never sending a request again by itself. */
        fun watched(client: OkHttpClient, once: SentOnce): OkHttpClient = client.newBuilder()
            .eventListener(once)
            .retryOnConnectionFailure(false)
            // OkHttp repeats a 503 that says "Retry-After: 0", with no switch for it.
            .addNetworkInterceptor { chain -> chain.proceed(chain.request()).newBuilder().removeHeader("Retry-After").build() }
            .build()
    }
}
