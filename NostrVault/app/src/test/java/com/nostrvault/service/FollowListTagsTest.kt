package com.nostrvault.service

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A kind 3 carries more than follows (Amethyst writes `t` and `a` tags). Only
 * 64-hex `p` tags are follows, and a publish keeps every other tag (C1).
 */
class FollowListTagsTest {
    private val alice = "a".repeat(64)
    private val bob = "b".repeat(64)
    private val carol = "c".repeat(64)
    private val own = listOf("client", EventPublisher.CLIENT_TAG)

    @Test fun onlyHexPTagsAreFollows() {
        val tags = listOf(
            listOf("p", alice, "wss://relay.example", "alice"),
            listOf("t", "bitcoin"),
            listOf("a", "30000:$bob:friends"),
            listOf("p", "bitcoin"),
            listOf("p", "B".repeat(64)),
            listOf("p"),
        )
        val result = ContactManager.parseContactList(tags)
        assertEquals(listOf(alice), result.pubkeys)
        assertEquals(1, result.relayPTagCount)
    }

    @Test fun publishKeepsOtherTagsAndHints() {
        val loaded = listOf(
            listOf("t", "bitcoin"),
            listOf("p", alice, "wss://relay.example", "alice"),
            listOf("a", "30000:$bob:friends"),
            listOf("p", bob),
        )
        assertEquals(
            listOf(
                listOf("t", "bitcoin"),
                listOf("p", alice, "wss://relay.example", "alice"),
                listOf("a", "30000:$bob:friends"),
                listOf("p", carol),
                own,
            ),
            ContactManager.contactListTags(listOf(alice, carol), loaded),
        )
    }

    @Test fun publishDropsJunkPTagsAndDuplicates() {
        val loaded = listOf(listOf("p", "bitcoin"), listOf("p", alice), listOf("p", alice, "wss://x"))
        assertEquals(listOf(listOf("p", alice), own), ContactManager.contactListTags(listOf(alice), loaded))
    }

    @Test fun publishDropsEmptyTags() {
        // Strict relays reject an event with an empty tag; never copy one forward.
        assertEquals(
            listOf(listOf("t", "nostr"), listOf("p", alice), own),
            ContactManager.contactListTags(listOf(alice), listOf(emptyList(), listOf("t", "nostr"), listOf("p", alice))),
        )
    }

    @Test fun noLoadedTagsIsPlainPTags() {
        assertEquals(listOf(listOf("p", alice), listOf("p", bob), own), ContactManager.contactListTags(listOf(alice, bob), emptyList()))
    }

    // User report, 3.5.4 (185): a follow made here kept Amethyst's client tag, so it read as Amethyst's.
    @Test fun anotherAppsClientTagBecomesOursInItsPlace() {
        val loaded = listOf(listOf("client", "Amethyst"), listOf("t", "nostr"), listOf("p", alice, "wss://x"))
        assertEquals(
            listOf(own, listOf("t", "nostr"), listOf("p", alice, "wss://x"), listOf("p", bob)),
            ContactManager.contactListTags(listOf(alice, bob), loaded),
        )
    }

    @Test fun everyOldClientTagGoesOnlyOneOfOursStays() {
        val tags = listOf(listOf("t", "a"), listOf("client", "Amethyst", "31990:x:y"), listOf("p", alice), listOf("client", EventPublisher.CLIENT_TAG))
        assertEquals(listOf(listOf("t", "a"), own, listOf("p", alice)), ContactManager.withOwnClientTag(tags))
        // Already ours: the same list back.
        assertEquals(listOf(listOf("p", alice), own), ContactManager.withOwnClientTag(listOf(listOf("p", alice), own)))
    }

    @Test fun anUnfollowTakesOnlyTheFollowAndTheOldClientTag() {
        val loaded = listOf(listOf("p", alice), listOf("client", "Amethyst"), listOf("p", bob, "", "bobby"), listOf("a", "30000:$bob:x"))
        assertEquals(
            listOf(listOf("p", alice), own, listOf("a", "30000:$bob:x")),
            ContactManager.contactListTags(listOf(alice), loaded),
        )
    }

}
