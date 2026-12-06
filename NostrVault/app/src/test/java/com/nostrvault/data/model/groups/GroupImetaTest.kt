package com.nostrvault.data.model.groups

import org.junit.Assert.assertEquals
import org.junit.Test

class GroupImetaTest {
    @Test fun readsImageAndVideoImetaOnly() {
        val tags = listOf(
            listOf("h", "g1"),
            listOf("imeta", "url https://b.example/aaa", "m image/jpeg", "dim 10x10"),
            listOf("imeta", "m video/mp4", "url https://b.example/bbb"),
            listOf("imeta", "url https://b.example/ccc", "m audio/mpeg"),
            listOf("imeta", "url https://b.example/ddd"),
            listOf("imeta", "url ftp://b.example/eee", "m image/png"),
            listOf("imeta", "url https://b.example/aaa", "m image/jpeg"),
        )
        assertEquals(
            listOf(GroupImeta("https://b.example/aaa", false), GroupImeta("https://b.example/bbb", true)),
            GroupImeta.list(tags),
        )
    }

    @Test fun messageKeepsItsMedia() {
        val e = GroupWireEvent.of("ab".repeat(32), "cd".repeat(32), 1, GroupKinds.CHAT,
            listOf(listOf("h", "g1"), listOf("imeta", "url https://b.example/aaa", "m image/webp")), "https://b.example/aaa")
        val m = GroupMessage.from(e, GroupRef("wss://r.example", "g1"), "")!!
        assertEquals(listOf(GroupImeta("https://b.example/aaa", false)), m.media)
    }
}
