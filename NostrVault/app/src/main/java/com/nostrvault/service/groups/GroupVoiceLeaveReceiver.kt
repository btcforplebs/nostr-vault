package com.nostrvault.service.groups

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

/** Leave on the voice room notification. Not exported: only our own PendingIntent reaches it. */
class GroupVoiceLeaveReceiver : BroadcastReceiver() {
    @EntryPoint
    @InstallIn(SingletonComponent::class)
    interface Deps {
        fun groupVoice(): GroupVoiceService
    }

    override fun onReceive(context: Context, intent: Intent) {
        EntryPointAccessors.fromApplication(context.applicationContext, Deps::class.java).groupVoice().leave()
    }
}
