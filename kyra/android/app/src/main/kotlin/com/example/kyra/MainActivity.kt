package com.example.kyra

import android.content.Intent
import android.provider.Settings
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isServiceEnabled" -> result.success(isServiceEnabled())

                    "openAccessibilitySettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(null)
                    }

                    "moveTaskToBack" -> {
                        moveTaskToBack(true)
                        result.success(null)
                    }

                    "showToast" -> {
                        val message = call.argument<String>("message").orEmpty()
                        Toast.makeText(this, message, Toast.LENGTH_LONG).show()
                        result.success(null)
                    }

                    "bringAppToFront" -> {
                        bringAppToFront()
                        result.success(null)
                    }

                    "captureUiTree" -> withService(result) { service ->
                        result.success(service.captureUiTree())
                    }

                    "executeAction" -> {
                        val action = call.argument<Map<String, Any?>>("action")
                        if (action == null) {
                            result.error("INVALID_ARGUMENT", "action map is required", null)
                        } else {
                            withService(result) { service ->
                                val (success, message) = service.executeAction(action)
                                result.success(mapOf("success" to success, "message" to message))
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private inline fun withService(result: MethodChannel.Result, block: (KyraAccessibilityService) -> Unit) {
        val service = KyraAccessibilityService.instance
        if (service == null) {
            result.error("UNAVAILABLE", "Accessibility service is not enabled", null)
        } else {
            block(service)
        }
    }

    private fun bringAppToFront() {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        startActivity(intent)
    }

    private fun isServiceEnabled(): Boolean {
        if (KyraAccessibilityService.instance != null) return true
        val enabled = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
        ) ?: return false
        val expected = "$packageName/${KyraAccessibilityService::class.java.name}"
        return enabled.split(':').any { it.equals(expected, ignoreCase = true) }
    }

    companion object {
        private const val CHANNEL = "com.kyra/accessibility"
    }
}
