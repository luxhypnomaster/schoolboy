package com.github.futpib.iroh_ssh_app

import android.graphics.PixelFormat
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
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
import io.flutter.embedding.android.FlutterFragment

/** Moves the live Flutter view into the overlay; the SSH service owns its PTY. */
internal class ScrollWindow(private val activity: MainActivity) {
    private val manager = activity.getSystemService(WindowManager::class.java)
    private var view: View? = null
    private var parent: ViewGroup? = null
    private var oldLayout: ViewGroup.LayoutParams? = null
    private var layout: WindowManager.LayoutParams? = null
    private var index = 0

    val showing get() = view != null

    fun show(width: Double, height: Double, edgeY: Double, edgeAnchor: Boolean) {
        check(Settings.canDrawOverlays(activity)) { "Разрешите показ поверх приложений." }
        val metrics = activity.resources.displayMetrics
        val params = layout ?: WindowManager.LayoutParams(
            0, 0,
            if (Build.VERSION.SDK_INT >= 26) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else WindowManager.LayoutParams.TYPE_PHONE,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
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
            insetTop = activity.window.decorView.rootWindowInsets?.stableInsetTop ?: 0
            insetRight = 0
        }
        val strip = (72 * metrics.density).toInt()
        params.width = maxOf(1, (screenWidth * width.coerceIn(.02, 1.0)).toInt())
        params.height = if (edgeAnchor) strip else maxOf(strip, (screenHeight * height).toInt())
        params.x = insetRight
        params.y = insetTop + if (edgeAnchor) ((screenHeight - strip) * edgeY).toInt() else 0
        val current = view
        if (current != null) {
            manager.updateViewLayout(current, params)
            if (activity.hasWindowFocus()) activity.moveTaskToBack(true)
            return
        }

        val flutter = activity.findViewById<View>(FlutterFragment.FLUTTER_VIEW_ID)
            ?: error("Экран Свитка ещё не готов.")
        val container = flutter.parent as? ViewGroup ?: error("Экран Свитка недоступен.")
        activity.window.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
        flutter.setBackgroundColor(Color.TRANSPARENT)
        makeTextureTransparent(flutter)
        index = container.indexOfChild(flutter)
        oldLayout = flutter.layoutParams
        container.removeView(flutter)
        try {
            manager.addView(flutter, params)
        } catch (error: Exception) {
            container.addView(flutter, index, oldLayout)
            throw error
        }
        view = flutter
        parent = container
        layout = params
        activity.moveTaskToBack(true)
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
            val input = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            input.hideSoftInputFromWindow(flutter.windowToken, 0)
            params.flags = params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        if (params.flags != previous) manager.updateViewLayout(flutter, params)
    }

    fun restore() {
        val flutter = view ?: return
        view = null
        layout = null
        manager.removeViewImmediate(flutter)
        parent?.addView(flutter, index, oldLayout)
        parent = null
        oldLayout = null
    }
}
