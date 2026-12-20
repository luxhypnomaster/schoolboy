package com.github.futpib.iroh_ssh_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.provider.Settings
import android.content.Context
import android.content.res.Configuration
import java.lang.ref.WeakReference
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterView
import io.flutter.plugin.common.MethodChannel

/** Foreground lifetime for the overlay. Rendering ownership is wired separately. */
class ScrollOverlayService : Service() {
    companion object {
        private var activityRef: WeakReference<MainActivity>? = null
        internal fun detachActivity(activity: MainActivity) {
            if (activityRef?.get() === activity) activityRef = null
        }
        internal fun bindChannel(context: Context, engine: FlutterEngine, activity: MainActivity) {
            activityRef = WeakReference(activity)
            val app = context.applicationContext
            MethodChannel(engine.dartExecutor.binaryMessenger, "schoolboy/scroll").setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "canFloat" -> result.success(Settings.canDrawOverlays(app))
                        "window" -> {
                            val host = activityRef?.get()
                            check(window?.showing == true || host != null) { "Open the app first." }
                            open(app, engine, host?.findViewById<FlutterView>(FlutterFragment.FLUTTER_VIEW_ID),
                                checkNotNull(call.argument<Double>("width")),
                                checkNotNull(call.argument<Double>("height")),
                                checkNotNull(call.argument<Double>("edgeY")),
                                call.argument<Boolean>("edgeAnchor") == true)
                            host?.moveTaskToBack(true)
                            result.success(null)
                        }
                        "focus" -> {
                            window?.focus(call.arguments == true)
                            result.success(null)
                        }
                        "hide" -> {
                            close(app)
                            app.startActivity(Intent(app, MainActivity::class.java).apply {
                                action = "schoolboy.scroll.SHOW_ACTIVITY"
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                            })
                            result.success(null)
                        }
                        else -> {
                            val host = activityRef?.get()
                            if (host == null) result.error("activity_required", "Open the app first.", null)
                            else host.handleScrollCall(call, result)
                        }
                    }
                } catch (error: Exception) {
                    result.error("scroll_android", error.message, null)
                }
            }
        }
        internal var window: ScrollWindow? = null
        internal var retainedEngine: FlutterEngine? = null
        internal fun open(context: Context, engine: FlutterEngine, host: FlutterView?, width: Double, height: Double, edgeY: Double, edgeAnchor: Boolean) {
            val existing = window
            if (existing != null && existing.showing) {
                existing.show(width, height, edgeY, edgeAnchor, engine)
                return
            }
            val candidate = ScrollWindow(context.applicationContext)
            val intent = Intent(context, ScrollOverlayService::class.java)
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
            else context.startService(intent)
            try {
                candidate.show(width, height, edgeY, edgeAnchor, engine, host)
                retainedEngine = engine
                window = candidate
            } catch (error: Exception) {
                context.stopService(intent)
                throw error
            }
        }
        internal fun close(context: Context) {
            window?.restore()
            window = null
            context.stopService(Intent(context, ScrollOverlayService::class.java))
        }
        const val ACTION_STOP = "schoolboy.scroll.STOP_OVERLAY"
        private const val CHANNEL = "scroll_overlay"
        private const val NOTIFICATION = 59101
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP || !Settings.canDrawOverlays(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL, "Свиток — плавающее окно", NotificationManager.IMPORTANCE_LOW
            ))
        }
        val stop = PendingIntent.getService(this, 0,
            Intent(this, ScrollOverlayService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this)
        startForeground(NOTIFICATION, builder
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("Свиток")
            .setContentText("Плавающее окно активно")
            .setOngoing(true)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Остановить", stop)
            .build())
        return START_NOT_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        retainedEngine?.let { MethodChannel(it.dartExecutor.binaryMessenger, "schoolboy/scroll").invokeMethod("metricsChanged", null) }
    }

    override fun onDestroy() {
        window?.restore()
        window = null
        retainedEngine?.let { MethodChannel(it.dartExecutor.binaryMessenger, "schoolboy/scroll").invokeMethod("shownActivity", null) }
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
