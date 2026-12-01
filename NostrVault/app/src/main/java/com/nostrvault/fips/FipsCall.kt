package com.nostrvault.fips

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * The open call on the FIPS call door, as `NvFipsCallsJSON` / `nativeCallsJSON`
 * reports it (fips-v2-android/src/call.rs).
 *
 * No seed fallback: a punch that never goes direct, or a direct link that
 * drops, is [state] `failed` with a [reason] ("no direct path", "connection
 * lost"), and the engine has already revoked the grant. Media packets must
 * stay under ~1100 bytes (the mesh MTU); bigger ones are dropped.
 */
@Serializable
data class FipsCall(
    @SerialName("call_id") val callId: String,
    val npub: String,
    /** `punching`, `direct` or `failed`. */
    val state: String,
    val reason: String? = null,
    @SerialName("rx_bytes") val rxBytes: Long = 0,
    @SerialName("tx_bytes") val txBytes: Long = 0,
    val dropped: Long = 0,
) {
    val isDirect: Boolean get() = state == "direct"
    val isFailed: Boolean get() = state == "failed"
}

@Serializable
internal data class FipsCalls(val calls: List<FipsCall> = emptyList())
