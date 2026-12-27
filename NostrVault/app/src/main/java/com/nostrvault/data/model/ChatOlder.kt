package com.nostrvault.data.model

/** What there is above the oldest message on this phone. */
enum class ChatOlder {
    /** Not asked yet. */
    MAYBE,
    LOADING,
    /** A relay was silent or refused: not the same as nothing older. */
    UNANSWERED,
    /** Every relay said there is nothing older. */
    NONE,
}
