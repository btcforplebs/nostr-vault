package com.nostrvault.data.local

import android.content.Context
import android.content.SharedPreferences
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import javax.inject.Inject
import javax.inject.Singleton

/**
 * The DM "Some messages use NIP-04 (legacy encryption)" banner, closed with its ✕ (Logen 12-10).
 * Once closed it stays hidden on this phone for every conversation. A setting on this device only:
 * never published, never synced to the account. Twin of Apple NIP04Banner and web nip04-banner.js.
 */
@Singleton
class Nip04BannerStore internal constructor(private val prefs: SharedPreferences) {
    @Inject constructor(@ApplicationContext context: Context) :
        this(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE))

    private val _dismissed = MutableStateFlow(prefs.getBoolean(KEY, false))
    val dismissed: StateFlow<Boolean> = _dismissed.asStateFlow()

    fun dismiss() {
        _dismissed.value = true
        prefs.edit().putBoolean(KEY, true).apply()
    }

    internal companion object {
        const val PREFS = "dm_banners"
        const val KEY = "nip04_banner_dismissed"
    }
}
