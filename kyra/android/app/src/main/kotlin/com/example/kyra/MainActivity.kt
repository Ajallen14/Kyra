package com.example.kyra

import android.app.SearchManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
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

                    "typeIntoFocusedInput" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val submit = call.argument<Boolean>("submit") ?: true
                        withService(result) { service ->
                            result.success(service.typeIntoFocusedInput(text, submit))
                        }
                    }

                    "launchApp" -> {
                        val appName = call.argument<String>("appName").orEmpty()
                        result.success(launchAppByName(appName))
                    }

                    "isAppInForeground" -> {
                        val appName = call.argument<String>("appName").orEmpty()
                        val pkg = findLaunchPackage(appName)
                        val foreground = pkg != null &&
                            KyraAccessibilityService.instance?.currentPackage() == pkg
                        result.success(foreground)
                    }

                    "webSearch" -> {
                        val query = call.argument<String>("query").orEmpty()
                        result.success(webSearch(query))
                    }

                    "mediaSearchInApp" -> {
                        val appName = call.argument<String>("appName").orEmpty()
                        val query = call.argument<String>("query").orEmpty()
                        // autoPlay accepted for API compatibility; search URIs
                        // open results but cannot start playback directly.
                        result.success(mediaSearchInApp(appName, query))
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

    /** Package for a display name: exact label match first, then substring either way. */
    private fun findLaunchPackage(name: String): String? {
        val target = name.trim().lowercase()
        if (target.isEmpty()) return null

        val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = packageManager.queryIntentActivities(query, 0)
        val match = apps.firstOrNull {
            it.loadLabel(packageManager).toString().lowercase() == target
        } ?: apps.firstOrNull {
            val label = it.loadLabel(packageManager).toString().lowercase()
            label.isNotEmpty() && (label.contains(target) || target.contains(label))
        } ?: return null
        return match.activityInfo.packageName
    }

    private fun launchAppByName(name: String): Boolean {
        val pkg = findLaunchPackage(name) ?: return false
        val launchIntent = packageManager.getLaunchIntentForPackage(pkg) ?: return false
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(launchIntent)
        return true
    }

    /** Hands the query to the default search app (usually Chrome) via ACTION_WEB_SEARCH. */
    private fun webSearch(query: String): Boolean {
        if (query.isBlank()) return false
        val intent = Intent(Intent.ACTION_WEB_SEARCH)
            .putExtra(SearchManager.QUERY, query)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (intent.resolveActivity(packageManager) == null) return false
        startActivity(intent)
        return true
    }

    /**
     * Opens in-app search for known media apps (Spotify/YouTube search URIs);
     * other apps are just launched. Returns "opened_search" | "launched_only" | "not_found".
     */
    private fun mediaSearchInApp(appName: String, query: String): String {
        val pkg = findLaunchPackage(appName) ?: return "not_found"
        val encoded = Uri.encode(query)
        val uri = when (pkg) {
            "com.spotify.music" -> Uri.parse("spotify:search:$encoded")
            "com.google.android.youtube" ->
                Uri.parse("https://www.youtube.com/results?search_query=$encoded")
            else -> {
                launchAppByName(appName)
                return "launched_only"
            }
        }
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            setPackage(pkg)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return try {
            startActivity(intent)
            "opened_search"
        } catch (e: ActivityNotFoundException) {
            launchAppByName(appName)
            "launched_only"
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
