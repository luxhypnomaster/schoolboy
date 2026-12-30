package schoolboy.clipboard

import android.annotation.TargetApi
import android.os.Build
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.inspector.WindowInspector
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import io.flutter.embedding.android.FlutterView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Attached only while Flutter is displaying an overlay menu. */
internal class OverlayMenuBack(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "schoolboy/overlay_menu_back")
    private var view: View? = null
    private var unregisterBack: (() -> Unit)? = null
    private var backDown = false

    private val detachListener = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) = Unit
        override fun onViewDetachedFromWindow(v: View) {
            if (view === v) disable()
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method != "setEnabled") {
                result.notImplemented()
            } else {
                try {
                    result.success(if (call.arguments == true) enable() else {
                        disable()
                        true
                    })
                } catch (e: Exception) {
                    disable()
                    result.error("overlay_back_unavailable", e.message, null)
                }
            }
        }
    }

    private fun overlayView(): View? {
        if (Build.VERSION.SDK_INT >= 29) {
            WindowInspector.getGlobalWindowViews().firstOrNull {
                it is FlutterView && it.isAttachedToWindow &&
                    (it.layoutParams as? WindowManager.LayoutParams)?.type ==
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            }?.let { return it }
        }
        // API 24–28 has no public WindowInspector. These are fields of the
        // pinned application dependency, not hidden Android framework APIs.
        val service = Class.forName("flutter.overlay.window.flutter_overlay_window.OverlayService")
        val instance = service.getDeclaredField("instance").apply { isAccessible = true }.get(null)
            ?: return null
        return (service.getDeclaredField("flutterView").apply { isAccessible = true }
            .get(instance) as? FlutterView)?.takeIf { it.isAttachedToWindow }
    }

    private fun enable(): Boolean {
        val target = overlayView() ?: return false
        if (view === target) return true
        disable()
        view = target
        target.addOnAttachStateChangeListener(detachListener)
        // The normal IME dispatch runs first. Do not intercept pre-IME keys
        // or use PRIORITY_OVERLAY (which would outrank the keyboard).
        target.setOnKeyListener { _, key, event ->
            if (key != KeyEvent.KEYCODE_BACK || !active(target)) {
                false
            } else {
                when (event.action) {
                    KeyEvent.ACTION_DOWN -> {
                        if (event.repeatCount == 0) backDown = true
                        true
                    }
                    KeyEvent.ACTION_UP -> {
                        if (backDown && !event.isCanceled) dispatch(target)
                        backDown = false
                        true
                    }
                    else -> false
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            unregisterBack = Api33.register(target) { dispatch(target) }
        }
        return true
    }

    private fun active(target: View): Boolean =
        view === target && target.isAttachedToWindow && target.isShown && target.hasWindowFocus() &&
            (((target.layoutParams as? WindowManager.LayoutParams)?.flags ?: 0) and
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) == 0

    private fun dispatch(target: View) {
        if (active(target)) channel.invokeMethod("back", null)
    }

    private fun disable() {
        val target = view
        view = null
        backDown = false
        unregisterBack?.invoke()
        unregisterBack = null
        target?.setOnKeyListener(null)
        target?.removeOnAttachStateChangeListener(detachListener)
    }

    fun dispose() {
        disable()
        channel.setMethodCallHandler(null)
    }

    @TargetApi(33)
    private object Api33 {
        fun register(view: View, back: () -> Unit): (() -> Unit)? {
            val dispatcher = view.findOnBackInvokedDispatcher() ?: return null
            val callback = OnBackInvokedCallback { back() }
            dispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT, callback)
            return { dispatcher.unregisterOnBackInvokedCallback(callback) }
        }
    }
}
