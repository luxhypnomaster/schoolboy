package com.github.futpib.iroh_ssh_app

import android.content.Context
import io.github.futpib.openkeychain_ssh.OpenKeychainBridge
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine

/**
 * Registers our platform channels on the foreground-service's FlutterEngine the
 * moment it's created, so the background isolate (which runs the SFTP transfers)
 * can drive the progress notifications and publish downloads via MediaStore —
 * without any of it touching the UI isolate. flutter_foreground_task does not
 * run GeneratedPluginRegistrant on the service engine, so this hook is how the
 * channels become reachable there.
 */
class FgtEngineListener(context: Context) : FlutterForegroundTaskLifecycleListener {
    private val appContext = context.applicationContext
    private var openKeychainMessenger: io.flutter.plugin.common.BinaryMessenger? = null

    override fun onEngineCreate(flutterEngine: FlutterEngine?) {
        val messenger = flutterEngine?.dartExecutor?.binaryMessenger ?: return
        ScrollDiagnostics.record(appContext, "SERVICE_ENGINE_CREATE")
        ScrollDiagnostics.register(messenger, appContext)
        MediaStoreSaver.register(messenger, appContext)
        TransferNotificationManager.register(messenger, appContext)
        OpenKeychainBridge.register(messenger, appContext)
        io.flutter.plugin.common.MethodChannel(messenger, "schoolboy/emergency_overlay").setMethodCallHandler { call, result ->
            if (call.method != "close") {
                result.notImplemented()
            } else {
                try {
                    MainActivity.cancelOverlayOperation()
                    appContext.stopService(android.content.Intent(appContext,
                        flutter.overlay.window.flutter_overlay_window.OverlayService::class.java))
                    ScrollDiagnostics.record(appContext, "WINDOW_EMERGENCY_CLOSE")
                    result.success(true)
                } catch (e: Exception) {
                    result.error("overlay_close_failed", e.message, null)
                }
            }
        }
        openKeychainMessenger = messenger
    }

    override fun onTaskStart(starter: FlutterForegroundTaskStarter) {}

    override fun onTaskRepeatEvent() {}

    override fun onTaskDestroy() { ScrollDiagnostics.record(appContext, "SERVICE_TASK_DESTROY") }

    override fun onEngineWillDestroy() {
        ScrollDiagnostics.record(appContext, "SERVICE_ENGINE_DESTROY")
        openKeychainMessenger?.let(OpenKeychainBridge::unregister)
        openKeychainMessenger = null
        TransferNotificationManager.unregister()
    }
}
