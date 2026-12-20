package com.github.futpib.iroh_ssh_app

import android.content.Intent
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private var lifecycleListenerRegistered = false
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
                    "import" -> checkNotNull(scrollFiles).importFile(result)
                    "export" -> checkNotNull(scrollFiles).exportFile(
                        checkNotNull(call.argument<String>("path")),
                        call.argument<Boolean>("share") == true, result)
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
