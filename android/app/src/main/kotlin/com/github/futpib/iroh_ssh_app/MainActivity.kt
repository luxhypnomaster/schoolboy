package com.github.futpib.iroh_ssh_app

import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.provider.Settings
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private var lifecycleListenerRegistered = false
        private const val OVERLAY_PERMISSION = 59100
        private const val SHOW_ACTIVITY = "schoolboy.scroll.SHOW_ACTIVITY"
    }

    private val scrollWindow by lazy { ScrollWindow(this) }
    private var scrollFiles: ScrollFiles? = null
    private var scrollChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null

    override fun getRenderMode() = RenderMode.texture

    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AppUpdates.register(messenger, this)
        MediaStoreSaver.register(messenger, this)
        val channel = MethodChannel(messenger, "schoolboy/scroll")
        scrollChannel = channel
        scrollFiles = ScrollFiles(this, channel).also { it.receive(intent) }
        channel.setMethodCallHandler(::handleScrollCall)
        if (!lifecycleListenerRegistered) {
            lifecycleListenerRegistered = true
            FlutterForegroundTaskPlugin.addTaskLifecycleListener(FgtEngineListener(applicationContext))
        }
    }

    private fun handleScrollCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "canFloat" -> result.success(Settings.canDrawOverlays(this))
                "requestFloat" -> {
                    if (Settings.canDrawOverlays(this)) {
                        result.success(true)
                    } else {
                        check(permissionResult == null) { "Запрос разрешения уже открыт." }
                        val settings = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName"))
                        startActivityForResult(settings, OVERLAY_PERMISSION)
                        permissionResult = result
                    }
                }
                "window" -> {
                    scrollWindow.show(
                        checkNotNull(call.argument<Double>("width")),
                        checkNotNull(call.argument<Double>("height")),
                        checkNotNull(call.argument<Double>("edgeY")),
                        call.argument<Boolean>("edgeAnchor") == true,
                        checkNotNull(flutterEngine),
                    )
                    result.success(null)
                }
                "hide" -> {
                    if (scrollWindow.showing) {
                        startActivity(Intent(this, MainActivity::class.java).apply {
                            action = SHOW_ACTIVITY
                            addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        })
                        scrollWindow.restore()
                    }
                    result.success(null)
                }
                "focus" -> {
                    scrollWindow.focus(call.arguments == true)
                    result.success(null)
                }
                "import" -> checkNotNull(scrollFiles).importFile(result)
                "export" -> checkNotNull(scrollFiles).exportFile(
                    checkNotNull(call.argument<String>("path")),
                    call.argument<Boolean>("share") == true,
                    result,
                )
                "takeSharedFile" -> result.success(scrollFiles?.takeSharedFile())
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("scroll_android", error.message, null)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        when (intent.action) {
            Intent.ACTION_SEND -> {
                if (scrollWindow.showing) scrollWindow.restore()
                scrollChannel?.invokeMethod("shownActivity", null)
                scrollFiles?.receive(intent)
            }
            SHOW_ACTIVITY -> Unit
            else -> if (scrollWindow.showing) {
                moveTaskToBack(true)
                scrollChannel?.invokeMethod("showScroll", null)
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == OVERLAY_PERMISSION) {
            permissionResult?.success(Settings.canDrawOverlays(this))
            permissionResult = null
        } else {
            scrollFiles?.onResult(requestCode, resultCode, data)
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (scrollWindow.showing) scrollChannel?.invokeMethod("metricsChanged", null)
    }

    override fun onResume() {
        super.onResume()
        if (scrollWindow.showing) {
            window.decorView.post {
                if (scrollWindow.showing) moveTaskToBack(true)
            }
        }
    }

    override fun onStop() {
        super.onStop()
        if (scrollWindow.showing) flutterEngine?.lifecycleChannel?.appIsResumed()
    }

    override fun onDestroy() {
        scrollWindow.restore()
        scrollChannel?.setMethodCallHandler(null)
        scrollFiles?.close()
        super.onDestroy()
    }
}
