package com.nostrvault.ui.notification

import com.nostrvault.ui.screens.profile.ProfileOwnPosts
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** meshign#33 items 2 and 3 on Android: one follow result; your new post on your own profile only. */
class FollowResultSupersedeTest {
    @Test fun aFailedPublishTakesDownThatPersonsFollowedPill() {
        val followed = FollowNotification(recipientName = "A", kind = FollowKind.FOLLOWED, pubkey = "a")
        val unfollowed = FollowNotification(recipientName = "B", kind = FollowKind.UNFOLLOWED, pubkey = "b")
        val other = FollowNotification(recipientName = "C", kind = FollowKind.FOLLOWED, pubkey = "c")
        val error = FollowNotification(recipientName = "A", kind = FollowKind.FAILED("x"), pubkey = "a")
        val pending = FollowNotification(recipientName = "A", kind = FollowKind.PENDING(true), pubkey = "a")
        val all = listOf(followed, unfollowed, other, error, pending)
        assertEquals(listOf(followed.id), FollowResultSupersede.pillsToDrop(all, listOf("a")))
        assertEquals(listOf(followed.id, unfollowed.id), FollowResultSupersede.pillsToDrop(all, listOf("a", "b")))
        assertTrue(FollowResultSupersede.pillsToDrop(all, listOf("z")).isEmpty())
    }

    @Test fun errorsAndOthersStay() {
        assertFalse(FollowResultSupersede.dropsPill(isFailure = true, pillSubjects = setOf("a"), failedSubjects = setOf("a")))
        assertFalse(FollowResultSupersede.dropsPill(isFailure = false, pillSubjects = setOf("b"), failedSubjects = setOf("a")))
        assertTrue(FollowResultSupersede.dropsPill(isFailure = false, pillSubjects = setOf("a"), failedSubjects = setOf("a", "b")))
    }

    @Test fun aNewPostJoinsOnlyItsAuthorsProfile() {
        assertTrue(ProfileOwnPosts.belongs(author = "ABC", profilePubkey = "abc"))
        assertFalse(ProfileOwnPosts.belongs(author = "abc", profilePubkey = "def"))
        assertFalse(ProfileOwnPosts.belongs(author = "abc", profilePubkey = ""))
    }
}
