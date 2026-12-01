package com.nostrvault.ui.screens.calls

import com.nostrvault.service.calls.CallState
import com.nostrvault.service.calls.CallType
import com.nostrvault.service.calls.EndReason

/** The words the call screens share (web `components/calls/call-view.js`, same sentences). */
object CallWords {
    /** Accept's and Call's sentence: what a direct call shows the other person (plan §1). */
    const val DIRECT_CALL_NOTE = "Direct call. They'll see your internet address (IP), not your home network."

    /** Settings › Calls' footer. */
    const val CALLS_NOTE = "Only people you follow can ring you. $DIRECT_CALL_NOTE " +
        "Calls connect directly with no server in the middle, so some networks can't connect."

    val RING_CHOICES = listOf(30, 45, 60, 90, 120)
    val STALE_CHOICES = listOf(20, 30, 45, 60)

    fun clock(ms: Long): String {
        val s = (ms / 1000).coerceAtLeast(0)
        return "${s / 60}:${(s % 60).toString().padStart(2, '0')}"
    }

    /** The line under the name. [connectedAt] is when this call connected (ms), for the clock. */
    fun status(state: CallState, now: Long, connectedAt: Long?): String = when (state) {
        is CallState.Offering -> "Calling…"
        is CallState.Incoming -> if (state.type == CallType.VIDEO) "Video call" else "Voice call"
        is CallState.Connecting -> "Connecting…"
        is CallState.Connected -> clock(now - (connectedAt ?: now))
        is CallState.Ended -> ended(state)
        CallState.Idle -> ""
    }

    fun ended(state: CallState.Ended): String = when (state.reason) {
        EndReason.HANGUP, EndReason.PEER_HANGUP -> "Call ended"
        EndReason.REJECTED, EndReason.PEER_REJECTED -> "Declined"
        EndReason.PEER_BUSY -> "Busy"
        EndReason.NO_ANSWER -> "No answer"
        EndReason.MISSED -> "Missed call"
        EndReason.ANSWERED_ELSEWHERE -> "Answered on another device"
        EndReason.REJECTED_ELSEWHERE -> "Declined on another device"
        EndReason.CONNECT_FAILED -> state.detail ?: "Couldn't connect"
        EndReason.CONNECTION_LOST -> state.detail ?: "Connection lost."
        EndReason.ERROR -> state.detail ?: "Call failed"
    }

    /** Which call view shows: none, the incoming call, the bar (a minimised call) or the call screen. */
    enum class View { NONE, INCOMING, BAR, SCREEN }

    fun view(state: CallState, minimised: Boolean): View = when (state) {
        CallState.Idle -> View.NONE
        is CallState.Incoming -> View.INCOMING
        is CallState.Ended -> View.SCREEN
        else -> if (minimised) View.BAR else View.SCREEN
    }

    fun seconds(s: Int) = if (s % 60 == 0) "${s / 60} min" else "$s s"
}
