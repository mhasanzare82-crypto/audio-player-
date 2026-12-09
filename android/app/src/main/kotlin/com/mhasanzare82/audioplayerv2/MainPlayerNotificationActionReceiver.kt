package com.mhasanzare82.audioplayerv2

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class MainPlayerNotificationActionReceiver : BroadcastReceiver() {
    companion object {
        const val EXTRA_ACTION = "player_action"
    }

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.getStringExtra(EXTRA_ACTION) ?: return
        val dispatch = Intent(MainActivity.ACTION_DISPATCH_NOTIFICATION_ACTION)
            .setPackage(context.packageName)
            .putExtra(MainActivity.EXTRA_NOTIFICATION_ACTION, action)
        context.sendBroadcast(dispatch)
    }
}
