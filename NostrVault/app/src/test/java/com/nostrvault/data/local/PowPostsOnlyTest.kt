package com.nostrvault.data.local

import android.content.Context
import android.content.SharedPreferences
import io.mockk.every
import io.mockk.mockk
import org.junit.Assert.assertEquals
import org.junit.Test

/** Proof of work is for posts: a reaction or a private message is never mined, whatever an older version saved. */
class PowPostsOnlyTest {
    /** What an older version could have left on the phone, every switch on. */
    private val saved = mutableMapOf<String, Any>(
        "pow_note_enabled" to true, "pow_note_difficulty" to 20,
        "pow_reaction_enabled" to true, "pow_reaction_difficulty" to 24,
        "pow_dm_enabled" to true, "pow_dm_difficulty" to 24,
    )

    private fun prefs(): PowPreferences {
        val editor = mockk<SharedPreferences.Editor>()
        every { editor.remove(any()) } answers { saved.remove(firstArg<String>()); editor }
        every { editor.putBoolean(any(), any()) } answers { saved[firstArg()] = secondArg<Boolean>(); editor }
        every { editor.apply() } returns Unit
        val shared = mockk<SharedPreferences>()
        every { shared.contains(any()) } answers { firstArg<String>() in saved }
        every { shared.getBoolean(any(), any()) } answers { saved[firstArg()] as Boolean? ?: secondArg() }
        every { shared.getInt(any(), any()) } answers { saved[firstArg()] as Int? ?: secondArg() }
        every { shared.edit() } returns editor
        val context = mockk<Context>()
        every { context.getSharedPreferences(any(), any()) } returns shared
        return PowPreferences(context)
    }

    @Test fun `posts are mined at the saved difficulty`() {
        val pow = prefs()
        for (kind in listOf(1, 6, 30023)) assertEquals("kind $kind", 20, pow.difficultyForKind(kind))
    }

    @Test fun `posts are mined at 16 bits on a fresh install`() {
        saved.clear()
        assertEquals(16, prefs().difficultyForKind(1))
    }

    @Test fun `posts are not mined with the switch off`() {
        val pow = prefs()
        pow.setNoteEnabled(false)
        assertEquals(0, pow.difficultyForKind(1))
    }

    @Test fun `reactions and private messages are never mined`() {
        val pow = prefs()
        for (kind in listOf(7, 17, 4, 13, 14, 15, 1059)) assertEquals("kind $kind", 0, pow.difficultyForKind(kind))
    }

    @Test fun `the old reaction and message values are deleted, the post ones stay`() {
        prefs()
        assertEquals(setOf("pow_note_enabled", "pow_note_difficulty"), saved.keys)
    }
}
