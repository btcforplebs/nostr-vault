package com.nostrvault.relay

import com.nostrvault.ui.components.PostStyle
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Test

/** Appearance → Posts: Carded by default, key `postStyle` shared with iOS and web. */
class PostStyleConfigTest {

    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun `defaults to carded`() {
        assertEquals(PostStyle.CARDED, PostStyle.from(HavenConfig().postStyle))
    }

    @Test
    fun `a config saved before the setting existed reads as carded`() {
        val old = json.decodeFromString(HavenConfig.serializer(), """{"ownerNpub":"npub1owner"}""")
        assertEquals(PostStyle.CARDED, PostStyle.from(old.postStyle))
    }

    @Test
    fun `uncarded survives a save and load under the shared key`() {
        val saved = json.encodeToString(HavenConfig.serializer(), HavenConfig(postStyle = PostStyle.UNCARDED.key))
        assert(saved.contains("\"postStyle\":\"uncarded\"")) { saved }
        assertEquals(PostStyle.UNCARDED, PostStyle.from(json.decodeFromString(HavenConfig.serializer(), saved).postStyle))
    }

    @Test
    fun `an unknown or empty value reads as carded`() {
        assertEquals(PostStyle.CARDED, PostStyle.from("glass"))
        assertEquals(PostStyle.CARDED, PostStyle.from(""))
        assertEquals(PostStyle.CARDED, PostStyle.from(null))
    }
}
