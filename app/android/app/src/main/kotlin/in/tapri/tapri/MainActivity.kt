package `in`.tapri.tapri

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // No screenshots or screen recordings of chats and video calls, and the
        // app shows blank in the recent-apps list. Strangers' faces and
        // messages shouldn't be easy to capture and share.
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Voice filters: the app picks one; VoiceEffects applies it to the mic.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tapri/voice").setMethodCallHandler { call, result ->
            when (call.method) {
                "setEffect" -> result.success(VoiceEffects.set(call.argument<String?>("effect")))
                else -> result.notImplemented()
            }
        }
    }
}
