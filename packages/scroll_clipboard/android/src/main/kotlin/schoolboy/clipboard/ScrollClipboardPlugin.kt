package schoolboy.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.view.inspector.WindowInspector
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

class ScrollClipboardPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        channel = MethodChannel(binding.binaryMessenger, "schoolboy/clipboard").also {
            it.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "overlayGeometry" -> {
                            if (Build.VERSION.SDK_INT >= 29) {
                                val view = WindowInspector.getGlobalWindowViews().firstOrNull {
                                    it.isAttachedToWindow &&
                                        (it.layoutParams as? android.view.WindowManager.LayoutParams)?.type ==
                                        android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                                }
                                if (view == null) result.success(null)
                                else {
                                    val xy = IntArray(2)
                                    view.getLocationOnScreen(xy)
                                    val status = context.resources.getIdentifier("status_bar_height", "dimen", "android")
                                    result.success(listOf(xy[1], view.height,
                                        if (status != 0) context.resources.getDimensionPixelSize(status) else 0))
                                }
                            } else result.success(null)
                        }
                        "hasWindowFocus" -> {
                            if (Build.VERSION.SDK_INT >= 29) {
                                result.success(WindowInspector.getGlobalWindowViews().any {
                                    it.isAttachedToWindow && it.hasWindowFocus()
                                })
                            } else {
                                result.success(true)
                            }
                        }
                        "readText" -> {
                            val clip = clipboard.primaryClip
                            result.success(if (clip != null && clip.itemCount > 0)
                                clip.getItemAt(0).text?.toString() else null)
                        }
                        "writeText" -> {
                            val text = call.argument<String>("text")
                            if (text == null) result.error("invalid_text", null, null)
                            else {
                                clipboard.setPrimaryClip(ClipData.newPlainText("Scroll", text))
                                result.success(true)
                            }
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("clipboard_unavailable", "Clipboard operation failed", null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
