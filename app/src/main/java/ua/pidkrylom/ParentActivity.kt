package ua.pidkrylom

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewAssetLoader

/**
 * Режим батьків у додатку. Показує ту саму панель керування, що й сайт
 * (файли сайту вбудовані в APK), тож усе синхронізується через Supabase.
 */
class ParentActivity : Activity() {

    companion object {
        const val EXTRA_NAME = "name"
        const val EXTRA_ROLE = "role"
        private const val HOST = "appassets.androidplatform.net"
    }

    private lateinit var web: WebView

    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        UpdateActivity.checkAndOffer(this)
        val loader = WebViewAssetLoader.Builder()
            .setDomain(HOST)
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(this))
            .build()

        web = WebView(this).apply {
            setBackgroundColor(0xFFF3F5FA.toInt())
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.allowFileAccess = false
            addJavascriptInterface(Bridge(), "PkApp")
            webViewClient = object : WebViewClient() {
                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? =
                    loader.shouldInterceptRequest(request.url)

                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    val url = request.url
                    if (url.host == HOST) return false
                    // Посилання на інші сайти відкриваємо в браузері
                    runCatching { startActivity(Intent(Intent.ACTION_VIEW, url)) }
                    return true
                }
            }
        }
        setContentView(web)

        if (savedInstanceState != null) {
            web.restoreState(savedInstanceState)
        } else {
            val name = intent.getStringExtra(EXTRA_NAME)
            val role = intent.getStringExtra(EXTRA_ROLE)
            val url = Uri.parse("https://$HOST/assets/web/app.html").buildUpon()
                .appendQueryParameter("app", "1")
                .apply {
                    if (!name.isNullOrEmpty()) appendQueryParameter("name", name)
                    if (!role.isNullOrEmpty()) appendQueryParameter("role", role)
                    if (!name.isNullOrEmpty()) appendQueryParameter("mode", "reg")
                }
                .build()
            web.loadUrl(url.toString())
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        web.saveState(outState)
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (web.canGoBack()) {
            web.goBack()
        } else {
            @Suppress("DEPRECATION")
            super.onBackPressed()
        }
    }

    /** Кнопка на сторінці «Це телефон дитини» повертає до вибору ролі */
    inner class Bridge {
        @JavascriptInterface
        fun resetRole() {
            runOnUiThread {
                Prefs(this@ParentActivity).mode = null
                startActivity(Intent(this@ParentActivity, MainActivity::class.java))
                finish()
            }
        }
    }
}
