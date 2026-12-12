package com.taskflow.taskflow_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Reminds the user that wake-word listening is paused after a reboot.
 *
 * Android 14+ forbids starting a microphone foreground service from the
 * background, so this receiver deliberately posts a notification instead of
 * turning the microphone on. The user starts listening again from the app.
 */
class AssistantBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (
            action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        val prefs = context.getSharedPreferences(
            AssistantService.PREFS_NAME,
            Context.MODE_PRIVATE,
        )
        if (!prefs.getBoolean(AssistantService.KEY_ENABLED, false)) return
        AssistantNotifications.createChannels(context)
        AssistantNotifications.postStatus(
            context,
            context.getString(R.string.assistant_boot_title),
            context.getString(R.string.assistant_boot_text),
        )
    }
}
