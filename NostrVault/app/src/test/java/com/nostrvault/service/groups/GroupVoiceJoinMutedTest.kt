package com.nostrvault.service.groups

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Everyone joins a voice room muted (Logen 1ec19747): the join never turns the
 * microphone on, and the Join button never asks for it; only Unmute does.
 * A source guard, since the join needs a live LiveKit room to run.
 */
class GroupVoiceJoinMutedTest {
    private fun read(path: String) = File("src/main/java/com/nostrvault/$path").readText()

    @Test fun `the join leaves the microphone off and lands muted`() {
        val service = read("service/groups/GroupVoiceService.kt")
        val join = service.substringAfter("subscribeAudio(r)").substringBefore("fun setMuted(")
        assertFalse("join turns the mic on", "setMicrophoneEnabled(true)" in join)
        assertTrue("join must land muted", "muted = true" in join)
        assertTrue("only Unmute turns it on", "setMicrophoneEnabled(true)" in service.substringAfter("fun setMuted("))
    }

    @Test fun `Join asks for no microphone`() {
        val button = read("ui/screens/groups/GroupVoiceHeaderButton.kt")
        assertFalse("RECORD_AUDIO" in button)
    }
}
