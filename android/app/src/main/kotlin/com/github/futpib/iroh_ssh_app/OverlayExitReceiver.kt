package com.github.futpib.iroh_ssh_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import com.pravera.flutter_foreground_task.service.ForegroundService
import flutter.overlay.window.flutter_overlay_window.OverlayService

/** Native exit remains available even when both Flutter UI and SSH are stalled. */
class OverlayExitReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == EXIT) exit(context)
    }

    companion object {
        private const val EXIT = "schoolboy.scroll.EXIT"
        private const val CHANNEL = "scroll_exit"
        private const val ID = 4580

        fun show(context: Context) {
            if (!OverlayService.isRunning) return
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return
            val notification = if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL, "Управление Свитком", NotificationManager.IMPORTANCE_LOW))
                Notification.Builder(context, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val action = PendingIntent.getBroadcast(context, 0,
                Intent(context, OverlayExitReceiver::class.java).setAction(EXIT),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            notification.setSmallIcon(context.applicationInfo.icon)
                .setContentTitle("Свиток")
                .setContentText("Закрыть приложение и подключения")
                .setContentIntent(action)
                .setOngoing(true)
                .addAction(Notification.Action.Builder(context.applicationInfo.icon, "Выход", action).build())
            manager.notify(ID, notification.build())
        }

        fun cancel(context: Context) {
            context.getSystemService(NotificationManager::class.java).cancel(ID)
        }

        fun exit(context: Context) {
            MainActivity.finishOverlayActivity()
            context.stopService(Intent(context, OverlayService::class.java))
            context.stopService(Intent(context, ForegroundService::class.java))
            cancel(context)
            ScrollDiagnostics.record(context, "WINDOW_NATIVE_EXIT")
        }
    }
}
