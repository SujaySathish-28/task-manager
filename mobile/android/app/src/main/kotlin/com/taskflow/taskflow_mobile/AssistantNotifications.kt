package com.taskflow.taskflow_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log

/** Notification channels and builders for the foreground assistant service. */
internal object AssistantNotifications {
    private const val TAG = "AssistantNotifications"
    const val CHANNEL_ASSISTANT = "taskflow_assistant"
    const val CHANNEL_STATUS = "taskflow_assistant_status"
    const val NOTIFICATION_ASSISTANT = 7401
    const val NOTIFICATION_STATUS = 7402

    fun createChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val assistant = NotificationChannel(
            CHANNEL_ASSISTANT,
            context.getString(R.string.assistant_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = context.getString(R.string.assistant_channel_description)
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        val status = NotificationChannel(
            CHANNEL_STATUS,
            context.getString(R.string.assistant_status_channel_name),
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = context.getString(R.string.assistant_status_channel_description)
            setShowBadge(true)
        }
        manager.createNotificationChannels(listOf(assistant, status))
    }

    fun ongoing(context: Context, text: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ASSISTANT)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_assistant)
            .setContentTitle(context.getString(R.string.assistant_notification_title))
            .setContentText(text)
            .setContentIntent(openAppIntent(context))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .addAction(action(context, R.string.assistant_action_talk, AssistantService.ACTION_TALK, 2))
            .addAction(action(context, R.string.assistant_action_stop, AssistantService.ACTION_STOP, 3))
            .build()
    }

    fun postStatus(context: Context, title: String, text: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_STATUS)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_stat_assistant)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(openAppIntent(context))
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .build()
        try {
            manager.notify(NOTIFICATION_STATUS, notification)
        } catch (error: SecurityException) {
            Log.w(TAG, "Notification permission is not granted", error)
        }
    }

    fun cancelOngoing(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.cancel(NOTIFICATION_ASSISTANT)
    }

    private fun action(context: Context, title: Int, action: String, requestCode: Int): Notification.Action {
        val intent = Intent(context, AssistantService::class.java).setAction(action)
        val pending = PendingIntent.getService(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Action.Builder(
            Icon.createWithResource(context, R.drawable.ic_stat_assistant),
            context.getString(title),
            pending,
        ).build()
    }

    private fun openAppIntent(context: Context): PendingIntent {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: Intent(context, MainActivity::class.java)
        launch.addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP,
        )
        return PendingIntent.getActivity(
            context,
            1,
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
