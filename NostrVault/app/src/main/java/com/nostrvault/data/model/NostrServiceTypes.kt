package com.nostrvault.data.model

/**
 * Port of NostrServiceTypes.swift -- types for Nostr service layer.
 */

// ---------------------------------------------------------------------------
// Search results
// ---------------------------------------------------------------------------

data class GlobalSearchResults(
    val profiles: List<FeedProfile> = emptyList(),
    val notes: List<FeedNote> = emptyList(),
    /** People found by their bio, not their name: shown below the notes ([SearchResultsOrder]). */
    val bioProfiles: List<FeedProfile> = emptyList(),
) {
    val isEmpty: Boolean get() = profiles.isEmpty() && notes.isEmpty() && bioProfiles.isEmpty()
}

// ---------------------------------------------------------------------------
// Profile update signal (for efficient UI re-renders)
// ---------------------------------------------------------------------------

data class ProfileUpdateSignal(
    val generation: Int = 0,
    val pubkeys: Set<String> = emptySet(),
)
