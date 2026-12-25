package com.nostrvault.ui.screens.browser

import android.net.Uri
import android.webkit.WebResourceRequest
import android.webkit.WebView
import com.nostrvault.fips.MeshSiteFetcher
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Two ways a `.fips` link could still leave the browser's rules: X's open-in-Safari wrapper, and a website's redirect. */
class FipsWebViewClientLinkTest {
    private val npub = "npub1z2g42utgkc5tv49xgwy7lplfd8048vuwv9krcc23m828kdjm3cl68tgcyy"
    private val view = mockk<WebView>(relaxed = true) { every { url } returns "https://example.com/" }
    private val out = mutableListOf<String>()
    private val client = FipsWebViewClient(mockk<MeshSiteFetcher>(relaxed = true), guardInstalled = true).apply { onExternal = { out += it } }

    private fun follow(link: String, redirect: Boolean = false, main: Boolean = true): Boolean {
        val uri = mockk<Uri> { every { this@mockk.toString() } returns link }
        return client.shouldOverrideUrlLoading(view, mockk<WebResourceRequest>(relaxed = true) {
            every { url } returns uri
            every { isForMainFrame } returns main
            every { isRedirect } returns redirect
            every { hasGesture() } returns true
        })
    }

    @Test fun aWrappedFipsLinkNeverLeavesForAnotherBrowser() {
        for (link in listOf("http://$npub.fips/?a|b", "https://$npub.fips/?a|b", "http://$npub%2Efips/?a|b")) repeat(2) { assertTrue(follow("x-safari-$link")) }
        verify(exactly = 6) { view.loadUrl("http://$npub.fips/?a|b") }
        for (link in listOf("http://site.fips/{1}", "http://$npub.fips:0/")) repeat(2) { assertTrue(follow("x-safari-$link")) }
        verify(exactly = 6) { view.loadUrl(any()) }
        assertTrue(out.isEmpty())
    }

    @Test fun aWrappedWebLinkStillLeavesTheSecondTime() {
        repeat(2) { assertTrue(follow("x-safari-https://example.org/?a|b")) }
        assertEquals(listOf("https://example.org/?a|b"), out)
    }

    /** WebView never asks shouldInterceptRequest about where a redirect goes: only a fresh load reaches the mesh. */
    @Test fun aRedirectToAFipsSiteIsLoadedAfresh() {
        for (site in listOf("http://$npub.fips/", "http://$npub.fips:8080/{1}?a|b#c")) {
            assertTrue(follow(site, redirect = true))
            verify(exactly = 1) { view.loadUrl(site) }
            assertFalse("a tapped link just opens", follow(site))
        }
        assertTrue("never in a frame", follow("http://$npub.fips/", redirect = true, main = false))
        assertFalse(follow("https://example.org/?a|b", redirect = true))
        verify(exactly = 2) { view.loadUrl(any()) }
    }
}
