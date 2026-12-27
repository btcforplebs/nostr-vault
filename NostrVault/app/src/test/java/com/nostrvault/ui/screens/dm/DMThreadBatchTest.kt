package com.nostrvault.ui.screens.dm

import org.junit.Assert.assertEquals
import org.junit.Test

/** NV_MESSAGES_UX_CHECK 2026-11-18, B5 on Android. */
class DMThreadBatchTest {
    @Test fun `a send that fails after you left says so, naming who and what`() {
        assertEquals(
            "Your photo or video to Alice didn't send. Couldn't upload that photo.",
            DMSendFailure.leftChatFailure("Alice", hadMedia = true, error = DMPhotoUploadException()),
        )
        assertEquals(
            "Your message to Bob didn't send. The message could not be sent.",
            DMSendFailure.leftChatFailure("Bob", hadMedia = false, error = RuntimeException()),
        )
    }
}
