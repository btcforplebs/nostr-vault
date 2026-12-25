package com.nostrvault.service.audio

/**
 * Which accounts stream sats, by lowercase hex pubkey. Each account has its own switch, off until it is turned on there;
 * the rate and the limits stay one set for the device. Pure. Apple twin `Models/Audio/ValueStreamSwitches.swift`.
 */
data class ValueStreamSwitches(val on: Map<String, Boolean>) {
    fun isOn(account: String): Boolean = account.isNotEmpty() && on[account.lowercase()] == true

    fun with(account: String, value: Boolean): ValueStreamSwitches =
        if (account.isEmpty()) this else copy(on = on + (account.lowercase() to value))

    /** The account was removed: it starts off if it comes back. */
    fun without(account: String): ValueStreamSwitches = copy(on = on - account.lowercase())

    companion object {
        /**
         * [saved] once each account has its own. Before that there was one switch for all ([old]), and every account on
         * the device keeps what it said. Null while the accounts aren't known yet: ask again later, streaming stays off
         * until then.
         */
        fun load(saved: Map<String, Boolean>?, old: Boolean, accounts: Set<String>): ValueStreamSwitches? = when {
            saved != null -> ValueStreamSwitches(saved)
            accounts.isEmpty() -> null
            else -> ValueStreamSwitches(if (old) accounts.associate { it.lowercase() to true } else emptyMap())
        }
    }
}
