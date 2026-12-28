# API 24–28 fallback: fields of the pinned flutter_overlay_window dependency.
-keepclassmembers class flutter.overlay.window.flutter_overlay_window.OverlayService {
    private static flutter.overlay.window.flutter_overlay_window.OverlayService instance;
    private io.flutter.embedding.android.FlutterView flutterView;
}
-keepnames class flutter.overlay.window.flutter_overlay_window.OverlayService
