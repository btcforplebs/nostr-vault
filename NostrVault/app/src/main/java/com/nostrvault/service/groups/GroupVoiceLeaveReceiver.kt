package com.nostrvault.service.groups

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

/** Leave (and Mute) on the voice room notification. Not exported: only our own PendingIntents reach it. */
class GroupVoiceLeaveReceiver : BroadcastReceiver() {
    @EntryPoint
    @InstallIn(SingletonComponent::class)
    interface Deps {
        fun groupVoice(): GroupVoiceService
    }

    override fun onReceive(context: Context, intent: Intent) {
        val voice = EntryPointAccessors.fromApplication(context.applicationContext, Deps::class.java).groupVoice()
        if (intent.action == ACTION_MUTE) voice.setMuted(true) else voice.leave()
    }

    companion object {
        const val ACTION_MUTE = "com.nostrvault.groupvoice.MUTE"
    }
}
