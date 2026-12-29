package com.nostrvault.ui.screens.browser

import android.webkit.WebView
import com.nostrvault.fips.MeshSiteFetcher
import io.mockk.mockk
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

/** Two ways a tapped link closed the whole app: the page's process ended, and a phone with no WebView. */
class BrowserNoCrashTest {
    @Test fun aPageWhoseProcessEndedDoesNotTakeTheAppWithIt() {
        val gone = mutableListOf<WebView>()
        val client = FipsWebViewClient(mockk<MeshSiteFetcher>(relaxed = true), guardInstalled = true, ownDevices = { emptySet() }, takeTouch = { true })
            .apply { onGone = { gone += it } }
        val view = mockk<WebView>(relaxed = true)
        assertEquals("false ends the app", true, client.onRenderProcessGone(view, mockk(relaxed = true)))
        assertSame(view, gone.single())
    }

    @Test fun noWebViewIsAnAnswerNotACrash() {
        assertNull(orNoWebView<Any> { throw ExceptionInInitializerError("first try") })
        assertNull(orNoWebView<Any> { throw NoClassDefFoundError("second try") })
        assertNull(orNoWebView<Any> { throw RuntimeException("MissingWebViewPackageException") })
        assertEquals("page", orNoWebView { "page" })
        assertThrows(OutOfMemoryError::class.java) { orNoWebView<Any> { throw OutOfMemoryError() } }
    }
}
