package com.nostrvault.service

/**
 * Whether a failed follow edit's rollback must send the live feed REQ again (#4557). A failed follow doesn't: its tap
 * only added one author, so every relay's REQ still holds the list being put back, and a re-send just reloaded the
 * feed (user report, 3.5.4 (185), 2027-01-02). A failed unfollow does when a relay's last REQ was built after the
 * tap, without that person: the relay reconnected while the save waited, or a later tap re-sent the REQ (Tod).
 */
internal object FollowRollbackResend {
    /**
     * True when a [connected] relay's last primary REQ was built from follows ([sentFollows]) missing someone in
     * [restore]. A relay with no REQ recorded sends the current list when it does send one, so it needs nothing.
     */
    fun needed(restore: Collection<String>, sentFollows: Map<String, Set<String>>, connected: Collection<String>): Boolean =
        connected.any { relay -> sentFollows[relay]?.containsAll(restore) == false }
}
