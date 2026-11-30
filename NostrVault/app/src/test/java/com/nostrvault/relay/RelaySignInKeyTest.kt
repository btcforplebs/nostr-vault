package com.nostrvault.relay

import org.junit.Assert.assertEquals
import org.junit.Test

/** The engine gets the owner's key only when the owner signs with a key in the app. */
class RelaySignInKeyTest {
    private val owner = "npub1owner"
    private val key = "a".repeat(64)

    @Test
    fun localOwnerHandsOverTheKey() {
        assertEquals(key, RelaySignInKey.keyFor(HavenConfig(ownerNpub = owner, ownerHexKey = key, signingMode = "local")))
    }

    @Test
    fun bunkerOrAmberOwnerHandsOverNothing() {
        assertEquals("", RelaySignInKey.keyFor(HavenConfig(ownerNpub = owner, ownerHexKey = key, signingMode = "amber")))
        assertEquals(
            "",
            RelaySignInKey.keyFor(
                HavenConfig(ownerNpub = owner, ownerHexKey = key, accountSigningModes = mapOf(owner to "amber")),
            ),
        )
    }

    @Test
    fun readOnlyOwnerHandsOverNothing() {
        assertEquals("", RelaySignInKey.keyFor(HavenConfig(ownerNpub = owner, ownerHexKey = null)))
    }

    @Test
    fun noOwnerHandsOverNothing() {
        assertEquals("", RelaySignInKey.keyFor(HavenConfig(ownerNpub = "", ownerHexKey = key)))
    }
}
