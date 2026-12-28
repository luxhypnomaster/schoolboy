package schoolboy.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.view.inspector.WindowInspector
import android.view.WindowManager
import android.view.WindowInsets
import android.view.Gravity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

class ScrollClipboardPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null
    private var menuBack: OverlayMenuBack? = null
    private var savedFitInsets: Int? = null
    private var savedGravity: Int? = null
    private var anchoredView: java.lang.ref.WeakReference<android.view.View>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        menuBack = OverlayMenuBack(binding.binaryMessenger)
        val context = binding.applicationContext
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        channel = MethodChannel(binding.binaryMessenger, "schoolboy/clipboard").also {
            it.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "anchorExpandedOverlay" -> {
                            if (Build.VERSION.SDK_INT < 30) {
                                result.success(null)
                            } else {
                                val view = WindowInspector.getGlobalWindowViews().firstOrNull {
                                    it.isAttachedToWindow &&
                                        (it.layoutParams as? WindowManager.LayoutParams)?.type ==
                                        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                                }
                                val params = view?.layoutParams as? WindowManager.LayoutParams
                                if (view == null || params == null || params.width <= 0 || params.height <= 0) {
                                    result.success(null)
                                } else {
                                    val wm = view.context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                                    val metrics = wm.currentWindowMetrics
                                    val top = metrics.windowInsets.getInsetsIgnoringVisibility(
                                        WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout()).top
                                    val expanded = call.argument<Boolean>("expanded") == true
                                    // Explicit screen coordinates: do not let WindowManager apply
                                    // a second status-bar inset to the plugin's absolute position.
                                    if (expanded) {
                                        if (anchoredView?.get() !== view) {
                                            savedFitInsets = params.fitInsetsTypes
                                            savedGravity = params.gravity
                                            anchoredView = java.lang.ref.WeakReference(view)
                                        }
                                        params.setFitInsetsTypes(0)
                                        params.gravity = (params.gravity and Gravity.VERTICAL_GRAVITY_MASK.inv()) or Gravity.TOP
                                        params.y = top
                                        wm.updateViewLayout(view, params)
                                    } else if (anchoredView?.get() === view) {
                                        savedFitInsets?.let { params.setFitInsetsTypes(it) }
                                        savedGravity?.let { params.gravity = it }
                                        wm.updateViewLayout(view, params)
                                        anchoredView = null
                                        savedFitInsets = null
                                        savedGravity = null
                                    }
                                    result.success(listOf(top, params.y, params.gravity, params.fitInsetsTypes))
                                }
                            }
                        }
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
                                        if (Build.VERSION.SDK_INT >= 30) {
                                            val wm = view.context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                                            wm.currentWindowMetrics.windowInsets.getInsetsIgnoringVisibility(
                                                WindowInsets.Type.statusBars() or WindowInsets.Type.displayCutout()).top
                                        } else if (status != 0) context.resources.getDimensionPixelSize(status) else 0))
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
        menuBack?.dispose()
        menuBack = null
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
