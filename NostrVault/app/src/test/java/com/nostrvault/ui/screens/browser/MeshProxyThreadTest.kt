package com.nostrvault.ui.screens.browser

import android.os.Handler
import android.os.Looper
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.mockkStatic
import io.mockk.unmockkConstructor
import io.mockk.unmockkStatic
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** WebView's proxy call waits for the main thread, so an intercept thread must never make it with the lock held. */
class MeshProxyThreadTest {
    private val main = Executors.newSingleThreadExecutor()
    private val mainThread = main.submit<Thread> { Thread.currentThread() }.get()
    private val looper = mockk<Looper>()
    private val inside = CountDownLatch(1)
    private val calls = Collections.synchronizedList(mutableListOf<Boolean>())
    private val controller = mockk<ProxyController>()

    @Before fun up() {
        mockkStatic(Looper::class, WebViewFeature::class, ProxyController::class)
        mockkConstructor(Handler::class)
        every { Looper.getMainLooper() } returns looper
        every { Looper.myLooper() } answers { looper.takeIf { Thread.currentThread() === mainThread } }
        every { anyConstructed<Handler>().post(any()) } answers { main.execute(firstArg<Runnable>()); true }
        every { WebViewFeature.isFeatureSupported(any()) } returns true
        every { ProxyController.getInstance() } returns controller
        every { controller.setProxyOverride(any(), any(), any()) } answers { asWebView(); thirdArg<Runnable>().run() }
        every { controller.clearProxyOverride(any(), any()) } answers { asWebView(); secondArg<Runnable>().run() }
    }

    @After fun down() {
        main.shutdownNow()
        unmockkConstructor(Handler::class)
        unmockkStatic(Looper::class, WebViewFeature::class, ProxyController::class)
    }

    /** As the real one: off the main thread it waits for the main thread, and gives up with a crash. */
    private fun asWebView() {
        calls += Thread.currentThread() === mainThread
        inside.countDown()
        if (Thread.currentThread() !== mainThread) main.submit {}.get(2, TimeUnit.SECONDS)
    }

    @Test fun aPageLoadingWhileItsBrowserComesUpDoesNotLockUp() {
        val browser = Any()
        val claimed = main.submit { inside.await(500, TimeUnit.MILLISECONDS); MeshProxy.set(browser, mesh = false, wait = false) }
        MeshProxy.set(browser, mesh = true, wait = true)
        claimed.get(5, TimeUnit.SECONDS)
        main.submit { MeshProxy.release(browser) }.get(5, TimeUnit.SECONDS)
        assertTrue(calls.isNotEmpty())
        assertEquals("only the main thread tells WebView", emptyList<Boolean>(), calls.filter { !it })
    }
}
