package dev.rubiscolabs.browser

import android.app.Activity
import android.app.role.RoleManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null

    // Addresses that were asked for before the app could take them.
    private val pendingUrls = mutableListOf<String>()
    private var dartIsReady = false

    // The answer to the question of whether to become the default browser, which
    // the system asks of the user.
    private var pendingRoleResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        collectUrl(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // What the interface needs from the system, and has no plugin for.
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "rubisco/platform")
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "shareText" -> {
                        val text = call.argument<String>("text")
                        if (text == null) {
                            result.error("invalid", "There is nothing to share.", null)
                        } else {
                            shareText(text, call.argument<String>("subject"))
                            result.success(null)
                        }
                    }
                    // The app asks for what came before it could be told, and
                    // from then on is told as links come.
                    "takePendingUrls" -> {
                        dartIsReady = true
                        val urls = pendingUrls.toList()
                        pendingUrls.clear()
                        result.success(urls)
                    }
                    "isDefaultBrowser" -> result.success(isDefaultBrowser())
                    "requestDefaultBrowser" -> requestDefaultBrowser(result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        collectUrl(intent)
    }

    // A link another app asked this one to open.
    private fun collectUrl(intent: Intent?) {
        if (intent?.action != Intent.ACTION_VIEW) return
        val data: Uri = intent.data ?: return
        val scheme = data.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return
        val url = data.toString()
        val channel = this.channel
        if (dartIsReady && channel != null) {
            channel.invokeMethod("openUrl", url)
        } else {
            pendingUrls.add(url)
        }
    }

    // The system's keeper of roles, if it has one for browsers.
    private fun browserRoles(): RoleManager? =
        getSystemService(RoleManager::class.java)?.takeIf { it.isRoleAvailable(RoleManager.ROLE_BROWSER) }

    private fun isDefaultBrowser(): Boolean {
        val roles = browserRoles()
        if (roles != null) return roles.isRoleHeld(RoleManager.ROLE_BROWSER)
        val open = Intent(Intent.ACTION_VIEW, Uri.parse("http://www.example.com"))
        val chosen = packageManager.resolveActivity(open, PackageManager.MATCH_DEFAULT_ONLY)
        return chosen?.activityInfo?.packageName == packageName
    }

    // Asks the user, with the system's own question, to make this the default
    // browser. Answers with whether it is now.
    @Suppress("DEPRECATION")
    private fun requestDefaultBrowser(result: MethodChannel.Result) {
        if (isDefaultBrowser()) {
            result.success(true)
            return
        }
        val roles = browserRoles()
        if (roles == null || pendingRoleResult != null) {
            // Without a role to ask for, the user chooses in the settings.
            if (roles == null) startActivity(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
            result.success(false)
            return
        }
        pendingRoleResult = result
        startActivityForResult(roles.createRequestRoleIntent(RoleManager.ROLE_BROWSER), REQUEST_BROWSER_ROLE)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_BROWSER_ROLE) {
            pendingRoleResult?.success(resultCode == Activity.RESULT_OK && isDefaultBrowser())
            pendingRoleResult = null
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun shareText(text: String, subject: String?) {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            if (!subject.isNullOrEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
        }
        startActivity(Intent.createChooser(send, null))
    }

    private companion object {
        const val REQUEST_BROWSER_ROLE = 7301
    }
}
