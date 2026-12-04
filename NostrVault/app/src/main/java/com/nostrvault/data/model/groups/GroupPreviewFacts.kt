package com.nostrvault.data.model.groups

/**
 * What a group preview shows and offers (one-tap Join part 1,
 * RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2). Pure, so JVM tests run it.
 * Web twin: components/GroupPreview.jsx previewFacts / previewActions.
 */
data class GroupPreviewFacts(
    val name: String,
    val about: String,
    val pictureUrl: String?,
    /** Member count; null when the relay hides its 39002. */
    val members: Int?,
    /** Up to [FOLLOW_FACES] people you follow who are members. */
    val follows: List<String>,
    val followCount: Int,
    val kind: Kind,
    val isPrivate: Boolean,
    val loading: Boolean,
) {
    enum class Kind { OPEN, CLOSED, UNKNOWN }

    /** The buttons: Join for an open group; Join with code and Request for a closed one or one whose details are hidden. */
    data class Actions(
        val join: Boolean = false,
        val code: Boolean = false,
        val request: Boolean = false,
        val waiting: Boolean = false,
        val readOnly: Boolean = false,
    )

    companion object {
        const val FOLLOW_FACES = 3

        /** [info] and [members] only ever come from the relay's own key (GroupService). */
        fun of(
            ref: GroupRef,
            info: GroupInfo?,
            members: List<GroupMember>?,
            metadataLoaded: Boolean,
            problem: String?,
            follows: Collection<String>,
        ): GroupPreviewFacts {
            val mine = follows.toHashSet()
            val inIt = members.orEmpty().map { it.pubkey }.filter { it in mine }
            return GroupPreviewFacts(
                name = info?.name ?: ref.groupId,
                about = info?.about.orEmpty(),
                pictureUrl = info?.pictureUrl,
                members = members?.size,
                follows = inIt.take(FOLLOW_FACES),
                followCount = inIt.size,
                kind = when {
                    info == null -> Kind.UNKNOWN
                    info.isClosed -> Kind.CLOSED
                    else -> Kind.OPEN
                },
                isPrivate = info?.isPrivate == true,
                loading = info == null && !metadataLoaded && problem == null,
            )
        }

        fun actions(kind: Kind, requested: Boolean, canSign: Boolean): Actions = when {
            !canSign -> Actions(readOnly = true)
            requested -> Actions(waiting = true)
            kind == Kind.OPEN -> Actions(join = true)
            else -> Actions(code = true, request = true)
        }

        fun followLine(n: Int): String = if (n == 1) "1 person you follow is here" else "$n people you follow are here"

        fun membersLine(n: Int?): String = when (n) {
            null -> "Members hidden by the relay"
            1 -> "1 member"
            else -> "$n members"
        }
    }
}
