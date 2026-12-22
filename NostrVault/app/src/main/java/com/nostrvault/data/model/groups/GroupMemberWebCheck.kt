package com.nostrvault.data.model.groups

/**
 * Who is in a group, judged before you join it (Logen 2026-12-08): how many
 * of its members (39002) are outside your web, and how many are people you
 * blocked or muted. The join screen shows it as a warning line and leaves
 * Join working.
 *
 * - Judged on the open account's web as a thread is ([trusted] =
 *   `FeedService.threadTrustSet`: your follows and saved web, no public keys,
 *   no blocked people), the same reach `web` the chat's Reveal fold uses: a
 *   member the chat would fold as "outside your web" counts as outside here,
 *   one it would fold as "someone blocked or muted" counts as blocked.
 * - Blocked wins over everything, your own accounts included; otherwise your
 *   own accounts are never counted.
 * - Fails closed like every surface: a web not loaded yet trusts nobody but you.
 * - No member list (the relay hides it) is null, never "nobody outside".
 * Apple twin: Models/Groups/GroupMemberWebCheck.swift; web: components/GroupPreview.jsx.
 */
object GroupMemberWebCheck {
    data class Counts(val outside: Int, val blocked: Int) {
        val isClear: Boolean get() = outside == 0 && blocked == 0
    }

    fun counts(members: List<String>?, trusted: Set<String>, blocked: Set<String>, own: Set<String>): Counts? {
        if (members == null) return null
        // trusted and blocked are already lowercase hex (FeedService): no copy of
        // the whole web here. own is small, so it is normalised.
        val ownLower = own.mapTo(HashSet()) { it.lowercase() }
        var outside = 0
        var blockedCount = 0
        val seen = HashSet<String>()
        for (raw in members) {
            val key = raw.lowercase()
            if (key.isEmpty() || !seen.add(key)) continue
            when {
                key in blocked -> blockedCount++
                key in ownLower -> Unit
                key in trusted -> Unit
                else -> outside++
            }
        }
        return Counts(outside, blockedCount)
    }

    /** "12 members are outside your web · 2 people you blocked or muted are here". Null when there is nothing to warn about. */
    fun line(counts: Counts): String? {
        val parts = buildList {
            if (counts.outside > 0) add(if (counts.outside == 1) "1 member is outside your web" else "${counts.outside} members are outside your web")
            if (counts.blocked > 0) add(if (counts.blocked == 1) "1 person you blocked or muted is here" else "${counts.blocked} people you blocked or muted are here")
        }
        return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
    }

    /** Shown in place of the counts while [webReady] is false. */
    const val CHECKING_LINE = "Checking members against your web\u2026"

    /**
     * Whether the open [account]'s web is loaded enough to count members against
     * (iOS #3277, #3269): its follow list is known, and with follows, a saved web
     * built for this account ([webOwner]) at its current follow count
     * ([webFollows]). While the web loads, or right after an account switch, the
     * trusted set is only the follows (or the old account's), and the warning
     * marked too many members as outside.
     */
    fun webReady(account: String, followsKnown: Boolean, follows: Int, savedGraph: Int, webOwner: String?, webFollows: Int?): Boolean =
        account.isNotEmpty() && followsKnown &&
            (follows == 0 || (savedGraph > 0 && webOwner == account && webFollows == follows))

    /** Shown in place of the counts when the relay hides the member list. */
    const val HIDDEN_LINE = "Members hidden by the relay, so they can't be checked against your web"
}
