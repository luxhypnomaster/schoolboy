package com.github.futpib.iroh_ssh_app

import android.graphics.PixelFormat
import android.graphics.Color
import android.view.TextureView
import android.os.Build
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.content.Context
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.engine.FlutterEngine

/** Creates a separate overlay rendering surface while retaining the live Dart session. */
internal class ScrollWindow(private val context: Context) {
    private val manager = context.getSystemService(WindowManager::class.java)
    private var view: View? = null
    private var original: java.lang.ref.WeakReference<FlutterView>? = null
    private var engine: FlutterEngine? = null
    private var layout: WindowManager.LayoutParams? = null

    val showing get() = view != null

    fun show(width: Double, height: Double, edgeY: Double, edgeAnchor: Boolean, liveEngine: FlutterEngine, host: FlutterView? = null) {
        check(Settings.canDrawOverlays(context)) { "Разрешите показ поверх приложений." }
        val metrics = context.resources.displayMetrics
        val params = layout ?: WindowManager.LayoutParams(
            0, 0,
            if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.RIGHT
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            title = "Свиток"
        }
        val screenWidth: Int
        val screenHeight: Int
        val insetTop: Int
        val insetRight: Int
        if (Build.VERSION.SDK_INT >= 30) {
            val window = manager.currentWindowMetrics
            val insets = window.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            screenWidth = window.bounds.width() - insets.left - insets.right
            screenHeight = window.bounds.height() - insets.top - insets.bottom
            insetTop = insets.top
            insetRight = insets.right
        } else {
            screenWidth = metrics.widthPixels
            screenHeight = metrics.heightPixels
            insetTop = 0
            insetRight = 0
        }
        val strip = (72 * metrics.density).toInt()
        params.width = if (edgeAnchor) (24 * metrics.density).toInt().coerceIn(1, screenWidth.coerceAtLeast(1)) else maxOf(1, (screenWidth * width.coerceIn(.02, 1.0)).toInt())
        params.height = if (edgeAnchor) strip.coerceAtMost(screenHeight.coerceAtLeast(1)) else maxOf(strip, (screenHeight * height.coerceIn(0.0, 1.0)).toInt()).coerceAtMost(screenHeight.coerceAtLeast(1))
        params.x = insetRight
        params.y = insetTop + if (edgeAnchor) ((screenHeight - strip).coerceAtLeast(0) * edgeY.coerceIn(0.0, 1.0)).toInt() else 0
        val current = view
        if (current != null) {
            manager.updateViewLayout(current, params)
            return
        }

        val texture = FlutterTextureView(context).apply { isOpaque = false }
        val flutter = FlutterView(context, texture)
        flutter.setBackgroundColor(Color.TRANSPARENT)
        makeTextureTransparent(flutter)
        host?.detachFromFlutterEngine()
        try {
            flutter.attachToFlutterEngine(liveEngine)
            manager.addView(flutter, params)
        } catch (error: Exception) {
            flutter.detachFromFlutterEngine()
            host?.attachToFlutterEngine(liveEngine)
            throw error
        }
        view = flutter
        original = host?.let { java.lang.ref.WeakReference(it) }
        engine = liveEngine
        layout = params
    }

    private fun makeTextureTransparent(root: View) {
        if (root is TextureView) root.isOpaque = false
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) makeTextureTransparent(root.getChildAt(i))
        }
    }

    fun focus(focused: Boolean) {
        val flutter = view ?: return
        val params = layout ?: return
        val previous = params.flags
        if (focused) {
            params.flags = params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
        } else {
            val input = context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            input.hideSoftInputFromWindow(flutter.windowToken, 0)
            params.flags = params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        if (params.flags != previous) manager.updateViewLayout(flutter, params)
        if (focused) flutter.requestFocus() else flutter.clearFocus()
    }

    fun restore() {
        val flutter = view ?: return
        view = null
        layout = null
        manager.removeViewImmediate(flutter)
        (flutter as FlutterView).detachFromFlutterEngine()
        engine?.let { original?.get()?.attachToFlutterEngine(it) }
        original = null
        engine = null
    }
}
