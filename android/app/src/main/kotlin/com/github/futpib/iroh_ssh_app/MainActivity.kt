package com.github.futpib.iroh_ssh_app

import android.content.Intent
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent
    override fun getRenderMode(): RenderMode = RenderMode.texture
    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent

    override fun getRenderMode(): RenderMode = RenderMode.texture
    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent
    override fun getRenderMode(): RenderMode = RenderMode.texture
    override fun getTransparencyMode(): TransparencyMode = TransparencyMode.transparent
    companion object {
        private var lifecycleListenerRegistered = false
    }
    private var resumed = false
    private var pendingFileAction: (() -> Unit)? = null
    private fun withVisibleActivity(result: MethodChannel.Result, action: () -> Unit) {
        if (resumed) { action(); return }
        check(pendingFileAction == null) { "Диалог файлов уже ожидает запуска." }
        pendingFileAction = {
            try { action() } catch (error: Exception) {
                result.error("scroll_android", error.message, null)
            }
        }
        try {
            startActivity(Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            })
        } catch (error: Exception) {
            pendingFileAction = null
            throw error
        }
        android.os.Handler(mainLooper).postDelayed({
            if (pendingFileAction != null) {
                pendingFileAction = null
                result.error("scroll_activity_timeout", "Откройте Свиток для файловой операции.", null)
            }
        }, 5000)
    }

    override fun onPostResume() {
        super.onPostResume()
        resumed = true
        val action = pendingFileAction
        pendingFileAction = null
        action?.invoke()
    }

    override fun onPause() {
        resumed = false
        super.onPause()
    }

    private var scrollFiles: ScrollFiles? = null
    private var scrollChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AppUpdates.register(messenger, this)
        MediaStoreSaver.register(messenger, this)
        val channel = MethodChannel(messenger, "schoolboy/scroll")
        scrollChannel = channel
        scrollFiles = ScrollFiles(this, channel).also { it.receive(intent) }
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "import" -> withVisibleActivity(result) { checkNotNull(scrollFiles).importFile(result) }
                    "export" -> withVisibleActivity(result) { checkNotNull(scrollFiles).exportFile(
                        checkNotNull(call.argument<String>("path")),
                        call.argument<Boolean>("share") == true, result) }
                    "takeSharedFile" -> result.success(scrollFiles?.takeSharedFile())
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
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        scrollFiles?.onResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        scrollChannel?.setMethodCallHandler(null)
        scrollFiles?.close()
        super.onDestroy()
    }
}
