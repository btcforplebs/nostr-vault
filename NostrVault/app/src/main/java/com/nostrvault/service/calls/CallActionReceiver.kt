package com.nostrvault.service.calls

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import dagger.hilt.android.AndroidEntryPoint
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import javax.inject.Inject

/** Decline (ringing notification) and Hang up (ongoing call notification), without opening the app. */
@AndroidEntryPoint
class CallActionReceiver : BroadcastReceiver() {
    @Inject lateinit var controller: CallController

    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        CoroutineScope(Dispatchers.Default).launch {
            try {
                when (intent.action) {
                    ACTION_DECLINE -> controller.reject()
                    ACTION_HANGUP -> controller.hangup()
                }
            } finally {
                pending.finish()
            }
        }
    }

    companion object {
        const val ACTION_DECLINE = "com.nostrvault.calls.DECLINE"
        const val ACTION_HANGUP = "com.nostrvault.calls.HANGUP"

        fun intent(context: Context, action: String) = Intent(context, CallActionReceiver::class.java).setAction(action)
    }
}
