package com.nostrvault.service

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultCallback
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.relay.HavenConfig
import io.mockk.every
import io.mockk.mockk
import io.mockk.slot
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test

/**
 * What Amber's replies mean, through the real [AmberResultBridge]. Amber 7.x answers a decline with RESULT_OK and
 * `rejected` = true (IntentUtils.sendRejection), an approval with RESULT_OK and its extras, and gives RESULT_CANCELED
 * when it is closed without a reply.
 */
class AmberDeclineTest {
    private val owner = "a".repeat(64)
    private val peer = "b".repeat(64)
    private val resolver = mockk<ContentResolver> { every { query(any(), any(), any(), any(), any()) } returns null }
    private val context = mockk<Context> { every { contentResolver } returns resolver }
    private val configStore = mockk<ConfigStore> {
        every { config } returns MutableStateFlow(HavenConfig(ownerNpub = owner, signingMode = "amber"))
    }
    private val amber = AmberSignerService(context, configStore)

    /** Amber's screens opened, and its reply to each; past the last one, that again. */
    private var screens = 0
    private var replies = listOf<ActivityResult>()
    private var opens = true

    @Before
    fun setUp() {
        val answer = slot<ActivityResultCallback<ActivityResult>>()
        val launcher = mockk<ActivityResultLauncher<Intent>> {
            every { launch(any()) } answers {
                if (!opens) throw IllegalStateException("no signer app")
                answer.captured.onActivityResult(replies[minOf(screens++, replies.size - 1)])
            }
        }
        val activity = mockk<ComponentActivity> {
            every { registerForActivityResult(any<ActivityResultContract<Intent, ActivityResult>>(), capture(answer)) } returns launcher
        }
        AmberResultBridge.initialize(activity)
    }

    @After
    fun tearDown() = AmberResultBridge.detach()

    private fun reply(code: Int, vararg extras: Pair<String, String>, rejected: Boolean? = null): ActivityResult {
        val all = extras.toMap()
        val data = mockk<Intent> {
            every { getStringExtra(any()) } answers { all[firstArg()] }
            every { getBooleanExtra("rejected", any()) } answers { rejected ?: secondArg() }
            every { this@mockk.extras } returns null
        }
        return mockk { every { resultCode } returns code; every { this@mockk.data } returns data }
    }

    private val granted = reply(Activity.RESULT_OK, "result" to owner)
    private val declined = reply(Activity.RESULT_OK, "id" to "1", rejected = true)
    private fun closed(): ActivityResult = mockk { every { resultCode } returns Activity.RESULT_CANCELED; every { data } returns null }

    /** The grant screen comes once a session; then every sign has its own. */
    private fun answers(vararg next: ActivityResult) { replies = listOf(granted) + next }

    private fun sign() = runBlocking { amber.signEvent("{}") }

    private fun assertSaidNo() {
        try {
            sign()
            fail("a no must be thrown")
        } catch (e: IllegalStateException) {
            assertTrue("$e", e is SignerRejectedException)
            assertTrue("nothing knows it was a no", NIP46SignError.personSaidNo(e))
            assertFalse(NIP46SignError.meansNoAnswer(e))
        }
        assertEquals("asked again", 2, screens)
    }

    @Test
    fun `a decline is a no`() { answers(declined); assertSaidNo() }

    @Test
    fun `closed without a reply is a no, as before`() { answers(closed()); assertSaidNo() }

    @Test
    fun `an approval signs`() {
        answers(reply(Activity.RESULT_OK, "event" to "signed", "signature" to "sig"))
        assertEquals("signed", sign())
    }

    @Test
    fun `an approval that says it wasn't rejected signs`() {
        answers(reply(Activity.RESULT_OK, "event" to "signed", rejected = false))
        assertEquals("signed", sign())
    }

    @Test
    fun `an approval with no event is a failure, not a no`() {
        answers(reply(Activity.RESULT_OK, "signature" to "sig"), reply(Activity.RESULT_OK, "event" to ""))
        assertNull(sign())
        assertNull(sign())
        replies = listOf(mockk { every { resultCode } returns Activity.RESULT_OK; every { data } returns null })
        assertNull(sign())
    }

    @Test
    fun `no way to open Amber is a failure, not a no`() {
        opens = false
        assertNull(sign())
    }

    @Test
    fun `sign-in works, and declined it gives nothing`() = runBlocking {
        replies = listOf(granted, declined, closed())
        assertEquals(owner, amber.getPublicKey())
        assertNull(amber.getPublicKey())
        assertNull(amber.getPublicKey())
    }

    @Test
    fun `encrypting and decrypting work, and declined give nothing without throwing`() = runBlocking {
        answers(reply(Activity.RESULT_OK, "signature" to "text"), declined, closed(), reply(Activity.RESULT_OK, "result" to "old"))
        assertEquals("text", amber.nip44Encrypt("x", peer))
        assertNull(amber.nip44Decrypt("x", peer))
        assertNull(amber.nip04Decrypt("x", peer))
        assertEquals("old", amber.nip04Encrypt("x", peer))
    }

    @Test
    fun `the composer says the signer declined, and that the note is kept`() {
        val said = SignerPostFailure.message(SignerRejectedException().message)
        assertEquals("Not Posted: Your signer declined the request. Your note is still here and saved as a draft.", said)
    }
}
