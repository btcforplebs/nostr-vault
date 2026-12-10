package com.nostrvault.data.local

import android.content.SharedPreferences
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class Nip04BannerStoreTest {
    @Test
    fun `banner shows until closed`() {
        assertFalse(Nip04BannerStore(BoolPrefs()).dismissed.value)
    }

    @Test
    fun `closing hides it now and after the app restarts`() {
        val prefs = BoolPrefs()
        val store = Nip04BannerStore(prefs)
        store.dismiss()
        assertTrue(store.dismissed.value)
        assertTrue(prefs.bools[Nip04BannerStore.KEY] == true)
        // A new store over the same prefs (next launch, another conversation) keeps it hidden.
        assertTrue(Nip04BannerStore(prefs).dismissed.value)
    }
}

/** In-memory SharedPreferences holding booleans only. */
private class BoolPrefs : SharedPreferences {
    val bools = HashMap<String, Boolean>()
    override fun getBoolean(key: String, defValue: Boolean) = bools[key] ?: defValue
    override fun contains(key: String) = key in bools
    override fun getAll(): MutableMap<String, *> = bools.toMutableMap()
    override fun getString(key: String, defValue: String?) = defValue
    override fun getStringSet(key: String, defValues: MutableSet<String>?) = defValues
    override fun getInt(key: String, defValue: Int) = defValue
    override fun getLong(key: String, defValue: Long) = defValue
    override fun getFloat(key: String, defValue: Float) = defValue
    override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) {}
    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        val ops = mutableListOf<() -> Unit>()
        fun op(f: () -> Unit): SharedPreferences.Editor { ops += f; return this }
        override fun putBoolean(key: String, value: Boolean) = op { bools[key] = value }
        override fun remove(key: String) = op { bools.remove(key) }
        override fun clear() = op { bools.clear() }
        override fun putString(key: String, value: String?) = this
        override fun putStringSet(key: String, values: MutableSet<String>?) = this
        override fun putInt(key: String, value: Int) = this
        override fun putLong(key: String, value: Long) = this
        override fun putFloat(key: String, value: Float) = this
        override fun commit(): Boolean { ops.forEach { it() }; ops.clear(); return true }
        override fun apply() { commit() }
    }
}
