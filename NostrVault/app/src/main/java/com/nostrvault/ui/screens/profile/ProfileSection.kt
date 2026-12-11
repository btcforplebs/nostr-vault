package com.nostrvault.ui.screens.profile

enum class ProfileSection(val displayName: String) {
    NOTES("Notes"),
    MEDIA("Media"),
    REPLIES("Replies"),
    /** This person's kind-6 reposts, kept out of Notes. */
    REPOSTS("Reposts"),
    TAGGED("Tagged"),
    /** Long-form posts (kind 30023). Shown only when there are some. */
    ARTICLES("Articles"),
    /** Short videos (kind 34236). Shown only when there are some. */
    DIVINES("diVines"),
    /** Wavlake songs. Shown only when the artist is found. */
    MUSIC("Music"),
    /** Marketplace listings. Shown only when there are some, or on your own profile. */
    SHOP("Shop"),
    ;

    /** Sections that list notes, and page in older ones as you scroll. */
    val isNoteList: Boolean get() = this == NOTES || this == MEDIA || this == REPLIES || this == REPOSTS || this == TAGGED
}

/** Per-tab counts shown next to the section labels. */
data class ProfileCounts(
    val notes: Int = 0,
    val media: Int = 0,
    val replies: Int = 0,
    val reposts: Int = 0,
    val tagged: Int = 0,
)
