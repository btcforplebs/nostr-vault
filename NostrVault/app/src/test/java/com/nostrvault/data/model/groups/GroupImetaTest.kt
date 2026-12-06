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
            listOf(GroupImeta("https://b.example/aaa", false, ratio = 1f), GroupImeta("https://b.example/bbb", true)),
            GroupImeta.list(tags),
        )
    }

    @Test fun messageKeepsItsMedia() {
        val e = GroupWireEvent.of("ab".repeat(32), "cd".repeat(32), 1, GroupKinds.CHAT,
            listOf(listOf("h", "g1"), listOf("imeta", "url https://b.example/aaa", "m image/webp")), "https://b.example/aaa")
        val m = GroupMessage.from(e, GroupRef("wss://r.example", "g1"), "")!!
        assertEquals(listOf(GroupImeta("https://b.example/aaa", false)), m.media)
    }

    @Test fun readsDimAndPoster() {
        val tags = listOf(
            listOf("imeta", "url https://b.example/p", "m image/gif", "dim 480x270"),
            listOf("imeta", "url https://b.example/v", "m video/mp4", "dim 1080X1920", "image https://b.example/poster.jpg"),
            listOf("imeta", "url https://b.example/w", "m video/mp4", "dim 0x10", "thumb file:///etc/x"),
        )
        val list = GroupImeta.list(tags)
        assertEquals(480f / 270f, list[0].ratio!!, 1e-4f)
        assertEquals(null, list[0].poster)
        assertEquals(1080f / 1920f, list[1].ratio!!, 1e-4f)
        assertEquals("https://b.example/poster.jpg", list[1].poster)
        assertEquals(null, list[2].ratio)
        assertEquals(null, list[2].poster)
        assertEquals(null, GroupImeta.dimRatio("abc"))
        assertEquals(null, GroupImeta.dimRatio("10x"))
    }
}
