package com.github.futpib.iroh_ssh_app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import flutter.overlay.window.flutter_overlay_window.OverlayService
import flutter.overlay.window.flutter_overlay_window.WindowSetup
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.JSONMessageCodec
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun getRenderMode(): RenderMode = RenderMode.texture
    override fun getBackgroundMode(): io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode =
        io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode.transparent


    companion object {
        internal const val OVERLAY_MESSAGE_CHANNEL = "x-slayer/overlay_messenger"
        private const val PREPARE_OPERATION = "schoolboy.scroll.PREPARE_OPERATION"
        private var lifecycleListenerRegistered = false
        private var launchOwner: MainActivity? = null
        private var activeActivity: MainActivity? = null
        private var pendingPreparation: MethodChannel.Result? = null
        internal fun hasActivity(): Boolean =
            activeActivity?.let { !it.isFinishing && !it.isDestroyed } == true
        internal fun restoreOverlayMessenger() {
            activeActivity?.overlayMessenger?.let { messenger ->
                WindowSetup.getInstance().setMessenger(messenger)
                // The pinned plugin clears the shared handler when another
                // engine detaches. Rebind the actual Activity-to-overlay relay.
                messenger.setMessageHandler { message, reply ->
                    val engine = FlutterEngineCache.getInstance().get("myCachedEngine")
                    if (engine == null) reply.reply(null)
                    else BasicMessageChannel<Any>(engine.dartExecutor, OVERLAY_MESSAGE_CHANNEL,
                        JSONMessageCodec.INSTANCE).send(message, reply)
                }
            }
        }
        internal fun finishOverlayActivity() {
            cancelOverlayOperation()
            activeActivity?.finishAndRemoveTask()
        }
        fun cancelOverlayOperation() {
            pendingPreparation?.error("overlay_closed", "Свиток закрыт.", null)
            pendingPreparation = null
            activeActivity?.scrollChannel?.invokeMethod("overlayEmergencyClosed", null)
        }

        private fun prepareActivity(context: Context, result: MethodChannel.Result) {
            if (!OverlayService.isRunning) {
                result.error("overlay_closed", "Свиток закрыт.", null)
                return
            }
            if (hasActivity()) { result.success(true); return }
            if (pendingPreparation != null) {
                result.error("activity_pending", "Activity уже запускается.", null)
                return
            }
            pendingPreparation = result
            try {
                context.startActivity(Intent(context, MainActivity::class.java).apply {
                    action = PREPARE_OPERATION
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                })
            } catch (error: Exception) {
                pendingPreparation = null
                result.error("activity_unavailable", error.message, null)
                return
            }
            Handler(Looper.getMainLooper()).postDelayed({
                if (pendingPreparation === result) {
                    pendingPreparation = null
                    result.error("activity_timeout", "Activity не готова. Повторите запуск.", null)
                }
            }, 8000)
        }
    }
    private var resumed = false
    private var pendingFileAction: (() -> Unit)? = null
    private fun withVisibleActivity(result: MethodChannel.Result, action: () -> Unit) {
        if (resumed) { action(); return }
        check(pendingFileAction == null) { "Диалог файлов уже ожидает запуска." }
        val pending: () -> Unit = {
            try { action() } catch (error: Exception) {
                result.error("scroll_android", error.message, null)
            }
        }
        pendingFileAction = pending
        try {
            startActivity(Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            })
        } catch (error: Exception) {
            pendingFileAction = null
            throw error
        }
        android.os.Handler(mainLooper).postDelayed({
            if (pendingFileAction === pending) {
                pendingFileAction = null
                result.error("scroll_activity_timeout", "Откройте Свиток для системной операции.", null)
            }
        }, 5000)
    }

    override fun onPostResume() {
        super.onPostResume()
        resumed = true
        ScrollDiagnostics.record(this, "ACTIVITY_RESUME")
        val action = pendingFileAction
        pendingFileAction = null
        action?.invoke()
    }

    override fun onPause() {
        resumed = false
        ScrollDiagnostics.record(this, "ACTIVITY_PAUSE")
        super.onPause()
    }

    private var scrollFiles: ScrollFiles? = null
    private var scrollChannel: MethodChannel? = null
    private var overlayMessenger: BasicMessageChannel<Any>? = null

    private fun registerOverlayActivityChannel() {
        val overlayEngine = FlutterEngineCache.getInstance().get("myCachedEngine")
        if (overlayEngine != null) {
            val context = applicationContext
            MethodChannel(overlayEngine.dartExecutor, "schoolboy/overlay_activity")
                .setMethodCallHandler { call, result ->
                    when (call.method) {
                        "prepareActivity" -> prepareActivity(context, result)
                        "finishActivity" -> {
                            OverlayExitReceiver.cancel(context)
                            finishOverlayActivity()
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                }
        }
    }

    private fun resetInactiveOverlay() {
        check(!OverlayService.isRunning) { "Overlay still running" }
        val cache = FlutterEngineCache.getInstance()
        val previous = cache.get("myCachedEngine")
        cache.remove("myCachedEngine")
        previous?.destroy()
        val entry = DartExecutor.DartEntrypoint(
            FlutterInjector.instance().flutterLoader().findAppBundlePath(), "overlayMain")
        cache.put("myCachedEngine",
            FlutterEngineGroup(applicationContext).createAndRunEngine(applicationContext, entry))
        restoreOverlayMessenger()
        registerOverlayActivityChannel()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        overlayMessenger = BasicMessageChannel(
            messenger, OVERLAY_MESSAGE_CHANNEL, JSONMessageCodec.INSTANCE
        )
        ScrollDiagnostics.record(this, "ACTIVITY_ENGINE_CREATE")
        ScrollDiagnostics.register(messenger, this)
        AppUpdates.register(messenger, this)
        MediaStoreSaver.register(messenger, this)
        val channel = MethodChannel(messenger, "schoolboy/scroll")
        scrollChannel = channel
        activeActivity = this
        // The overlay engine also registers the pinned plugin. Point its shared
        // reply channel at the Activity after both engines have registered.
        restoreOverlayMessenger()
        registerOverlayActivityChannel()
        scrollFiles = ScrollFiles(this, channel).also { it.receive(intent) }
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "claimLaunch" -> {
                        if (intent.action == PREPARE_OPERATION) {
                            intent.action = null
                            val preparation = pendingPreparation
                            pendingPreparation = null
                            if (preparation != null && OverlayService.isRunning) {
                                preparation.success(true)
                            } else {
                                preparation?.error("overlay_closed", "Свиток закрыт.", null)
                                moveTaskToBack(true)
                            }
                            result.success(false)
                        } else if (launchOwner != null) result.success(false) else {
                            launchOwner = this
                            result.success(true)
                        }
                    }
                    "releaseLaunch" -> { if (launchOwner === this) launchOwner = null; result.success(true) }
                    "resetInactiveOverlay" -> { resetInactiveOverlay(); result.success(null) }
                    "showExitNotification" -> { OverlayExitReceiver.show(this); result.success(null) }
                    "cancelExitNotification" -> { OverlayExitReceiver.cancel(this); result.success(null) }
                    "exitApplication" -> { OverlayExitReceiver.exit(this); result.success(null) }
                    "import" -> withVisibleActivity(result) { checkNotNull(scrollFiles).importFile(result) }
                    "export" -> withVisibleActivity(result) { checkNotNull(scrollFiles).exportFile(
                        checkNotNull(call.argument<String>("path")),
                        call.argument<Boolean>("share") == true, result) }
                    "takeSharedFile" -> result.success(scrollFiles?.takeSharedFile())
                    "foreground" -> withVisibleActivity(result) { result.success(true) }
                    "background" -> result.success(moveTaskToBack(true))
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("scroll_android", error.message, null)
            }
        }
        if (!lifecycleListenerRegistered) {
            lifecycleListenerRegistered = true
            FlutterForegroundTaskPlugin.addTaskLifecycleListener(FgtEngineListener(applicationContext))
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == Intent.ACTION_SEND) scrollFiles?.receive(intent)
        if (intent.action == Intent.ACTION_MAIN && intent.hasCategory(Intent.CATEGORY_LAUNCHER)) {
            scrollChannel?.invokeMethod("showScroll", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        scrollFiles?.onResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        ScrollDiagnostics.record(this, "ACTIVITY_DESTROY")
        if (launchOwner === this) launchOwner = null
        if (activeActivity === this) activeActivity = null
        scrollChannel?.setMethodCallHandler(null)
        scrollFiles?.close()
        super.onDestroy()
        restoreOverlayMessenger()
    }
}
