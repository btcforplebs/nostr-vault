package com.nostrvault.data.local

import android.content.Context
import android.content.SharedPreferences
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Proof-of-work preferences for NIP-13 mining. Posts only: reactions and
 * private messages are never mined.
 * Backed by SharedPreferences for immediate persistence.
 * Port of PowPreferences.swift.
 */
@Singleton
class PowPreferences @Inject constructor(
    @ApplicationContext context: Context,
) {
    companion object {
        const val MIN_DIFFICULTY = 8
        const val MAX_DIFFICULTY = 32

        /** Slider stops between the ends, so it moves one bit at a time as the iOS stepper does. */
        const val SLIDER_STEPS = MAX_DIFFICULTY - MIN_DIFFICULTY - 1

        private const val PREFS_NAME = "pow_preferences"
        private const val KEY_NOTE_ENABLED = "pow_note_enabled"
        private const val KEY_NOTE_DIFFICULTY = "pow_note_difficulty"

        /** Saved by versions that also mined reactions and private messages. */
        private val RETIRED_KEYS =
            listOf("pow_reaction_enabled", "pow_reaction_difficulty", "pow_dm_enabled", "pow_dm_difficulty")
    }

    data class Snapshot(
        val noteEnabled: Boolean,
        val noteDifficulty: Int,
    )

    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    init {
        if (RETIRED_KEYS.any(prefs::contains)) {
            val edit = prefs.edit()
            RETIRED_KEYS.forEach { edit.remove(it) }
            edit.apply()
        }
    }

    private val _noteEnabled = MutableStateFlow(prefs.getBoolean(KEY_NOTE_ENABLED, true))
    val noteEnabled: StateFlow<Boolean> = _noteEnabled.asStateFlow()

    private val _noteDifficulty = MutableStateFlow(prefs.getInt(KEY_NOTE_DIFFICULTY, 16))
    val noteDifficulty: StateFlow<Int> = _noteDifficulty.asStateFlow()

    /** Thread-safe snapshot for background signing. */
    fun snapshot(): Snapshot = Snapshot(
        noteEnabled = prefs.getBoolean(KEY_NOTE_ENABLED, true),
        noteDifficulty = prefs.getInt(KEY_NOTE_DIFFICULTY, 16),
    )

    fun setNoteEnabled(enabled: Boolean) {
        _noteEnabled.value = enabled
        prefs.edit().putBoolean(KEY_NOTE_ENABLED, enabled).apply()
    }

    fun setNoteDifficulty(difficulty: Int) {
        val clamped = difficulty.coerceIn(MIN_DIFFICULTY, MAX_DIFFICULTY)
        _noteDifficulty.value = clamped
        prefs.edit().putInt(KEY_NOTE_DIFFICULTY, clamped).apply()
    }

    /** Resolve difficulty for a given event kind. Returns 0 if PoW is disabled for that kind. */
    fun difficultyForKind(kind: Int): Int {
        val snap = snapshot()
        return when (kind) {
            1, 6, 30023 -> if (snap.noteEnabled) snap.noteDifficulty else 0
            else -> 0
        }
    }
}
