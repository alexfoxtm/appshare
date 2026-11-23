package sill.android

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.SystemClock
import android.util.Log
import android.view.ActionMode
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.HttpAuthHandler
import android.webkit.ValueCallback
import android.webkit.WebChromeClient.FileChooserParams
import sill.protocol.Json
import sill.protocol.ScreenSignIn
import sill.protocol.ScreenSignInLink
import sill.protocol.Session
import sill.protocol.WindowList
import java.io.ByteArrayInputStream
import java.io.IOException
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The locked-Mac sign-in page. It loads only the packaged document at [ScreenSignIn.PAGE_URL].
 * The page's bytes stay in the WebView. This object does not read them, does not turn a
 * successful form into an unlock, and does not open the Mac console.
 */
class ScreenSignInHost(
    private val context: Context,
    private val main: Handler,
    private val chrome: (Boolean) -> Unit,
    private val attach: (View?) -> Unit,
    private val changed: () -> Unit,
) {
    private val link = ScreenSignInLink()
    private var web: WebView? = null
    private var owner: Session? = null
    private var ticking = false

    val notice: String? get() = link.notice
    val isOpen: Boolean get() = link.portalOpen

    fun offered(list: WindowList?, paired: Boolean, live: Boolean): String? = link.offered(list, paired, live)

    fun interactiveOffered(list: WindowList?, paired: Boolean, live: Boolean): Boolean =
        link.interactiveOffered(list, paired, live)

    fun handoffOffered(list: WindowList?, paired: Boolean, live: Boolean): Boolean =
        link.handoffOffered(list, paired, live)

    fun feedback(list: WindowList?, paired: Boolean, live: Boolean): String? = link.feedback(list, paired, live)

    fun start(owner: Session, list: WindowList?, paired: Boolean, live: Boolean) {
        val move = link.begin(list, paired, live, now())
        if (move.showPage) this.owner = owner
        apply(move)
    }

    fun onWire(owner: Session, payload: ByteArray) {
        if (this.owner === owner) apply(link.onWire(payload, now()))
    }

    fun onList(list: WindowList?, paired: Boolean, live: Boolean) = apply(link.onList(list, paired, live, now()))

    fun clear(cause: ScreenSignInLink.Cause) = apply(link.clear(cause, now()))

    private val tick = Runnable {
        ticking = false
        if (!link.busy) return@Runnable
        apply(link.tick(now()))
    }

    private var inputScheduled = false
    private val drainInput = Runnable {
        inputScheduled = false
        val bound = owner ?: return@Runnable
        val pair = link.takeInput(now())
        if (pair == null) {
            scheduleInput()
            return@Runnable
        }
        val gen = link.generation
        when (val result = bound.sendScreenSignInInput(pair) { flushed ->
            main.post {
                if (owner !== bound || link.generation != gen) return@post
                if (flushed) link.inputWritten(gen, now()) else link.revokeInput(gen)
                scheduleInput()
            }
        }) {
            ScreenSignIn.WriteResult.QUEUED -> Unit
            ScreenSignIn.WriteResult.STALE_SCOPE -> link.revokeInput(gen)
            ScreenSignIn.WriteResult.WRITER_CAPACITY -> apply(link.writeRejected(result))
        }
    }

    private fun scheduleInput() {
        if (inputScheduled) return
        val delay = link.inputDelay(now()) ?: return
        inputScheduled = true
        main.postDelayed(drainInput, delay)
    }

    private fun apply(move: ScreenSignInLink.Move) {
        move.failure?.let { Log.w("AppShareSignIn", "Sign-in ended: ${it.name}") }
        if (move.showPage && !openPage()) {
            apply(link.cancelUnsent(ScreenSignIn.MISSING_PAGE))
            return
        }
        val page = web
        val gen = link.generation
        val account = move.accountName
        if (account != null && page != null) setAccount(page, account, move.interactive, gen)
        val inbound = move.deliver
        val picture = move.picture
        if (page != null) {
            if (inbound != null) deliver(page, "window.AppShareSignInReceive(${Json.write(inbound)});true", gen)
            if (picture != null) deliver(page, "window.AppShareSignInPicture(${Json.write(picture)})===true", gen)
        }
        if (move.sent && page != null) {
            page.evaluateJavascript("try{window.AppShareSignInSent()}catch(e){}", null)
        }
        if (move.hidePage) {
            inputScheduled = false
            main.removeCallbacks(drainInput)
            page?.visibility = View.GONE
        }
        var failed: ScreenSignIn.WriteResult? = null
        for (bytes in move.writes) {
            val result = owner?.sendScreenSignIn(bytes, move.acceptedPicture) ?: ScreenSignIn.WriteResult.STALE_SCOPE
            if (result != ScreenSignIn.WriteResult.QUEUED) {
                failed = result
                break
            }
        }
        if (move.closed != null && page != null) {
            val arg = Json.write(move.closed)
            page.evaluateJavascript("try{AppShareSignInClosed($arg)}catch(e){}", null)
        }
        if (move.hidePage) destroyPage()
        if (!link.busy) owner = null
        changed()
        if (link.busy) schedule() else stopTick()
        if (failed != null && link.busy) apply(link.writeRejected(failed))
        scheduleInput()
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun openPage(): Boolean {
        if (web != null) return true
        val bytes = try {
            context.assets.open(ScreenSignIn.ASSET_PATH).use { it.readBytes() }
        } catch (_: IOException) {
            return false
        }
        if (!ScreenSignIn.pageMatches(bytes)) return false
        WebView.setWebContentsDebuggingEnabled(false)
        val view = LockedWeb(context)
        val gen = link.generation
        val settings = view.settings
        settings.javaScriptEnabled = true
        settings.allowFileAccess = false
        settings.allowContentAccess = false
        @Suppress("DEPRECATION")
        settings.allowFileAccessFromFileURLs = false
        @Suppress("DEPRECATION")
        settings.allowUniversalAccessFromFileURLs = false
        settings.blockNetworkLoads = true
        // The verified page displays its received JPEGs through local blob URLs.
        settings.blockNetworkImage = false
        settings.domStorageEnabled = false
        @Suppress("DEPRECATION")
        settings.databaseEnabled = false
        settings.cacheMode = WebSettings.LOAD_NO_CACHE
        settings.setGeolocationEnabled(false)
        settings.javaScriptCanOpenWindowsAutomatically = false
        settings.setSupportMultipleWindows(false)
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        settings.mediaPlaybackRequiresUserGesture = true
        view.isSaveEnabled = false
        view.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        view.isFocusable = true
        view.isFocusableInTouchMode = true
        view.setDownloadListener { _, _, _, _, _ -> }
        view.setOnCreateContextMenuListener { menu, _, _ -> menu.clear() }
        val cookies = CookieManager.getInstance()
        cookies.setAcceptCookie(false)
        cookies.setAcceptThirdPartyCookies(view, false)
        view.webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(consoleMessage: android.webkit.ConsoleMessage?) = true
            override fun onPermissionRequest(request: PermissionRequest) {
                request.deny()
            }
            override fun onShowFileChooser(
                webView: WebView?,
                filePathCallback: ValueCallback<Array<Uri>>?,
                fileChooserParams: FileChooserParams?,
            ): Boolean {
                filePathCallback?.onReceiveValue(null)
                return true
            }
            override fun onJsAlert(view: WebView?, url: String?, message: String?, result: android.webkit.JsResult?) = true.also { result?.cancel() }
            override fun onJsConfirm(view: WebView?, url: String?, message: String?, result: android.webkit.JsResult?) = true.also { result?.cancel() }
            override fun onJsPrompt(
                view: WebView?,
                url: String?,
                message: String?,
                defaultValue: String?,
                result: android.webkit.JsPromptResult?,
            ) = true.also { result?.cancel() }
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                return request.url?.toString() != ScreenSignIn.PAGE_URL
            }
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
                return intercept(request, bytes)
            }
            override fun onReceivedHttpAuthRequest(view: WebView, handler: HttpAuthHandler, host: String, realm: String) {
                handler.cancel()
            }
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                main.post {
                    if (web === view && link.generation == gen) apply(link.reject(ScreenSignIn.Failure.PROTOCOL))
                }
                return true
            }
        }
        view.addJavascriptInterface(Bridge(view, gen), "AppShareSignIn")
        web = view
        attach(view)
        chrome(true)
        view.loadUrl(ScreenSignIn.PAGE_URL)
        view.requestFocus()
        return true
    }

    private fun intercept(request: WebResourceRequest, pageBytes: ByteArray): WebResourceResponse {
        val uri = request.url
        val path = if (request.method == "GET" && uri != null && uri.scheme == "https" &&
            uri.host == "appassets.androidplatform.net" && uri.encodedQuery == null && uri.encodedFragment == null) {
            uri.path
        } else null
        val body = when (path) {
            "/assets/signin/index.html" -> pageBytes
            "/assets/signin/THIRD_PARTY_NOTICES.txt" -> readNotice()
            else -> null
        }
        if (body == null) return denied()
        val type = if (path == "/assets/signin/index.html") "text/html" else "text/plain"
        return WebResourceResponse(
            type, "utf-8", 200, "OK",
            mapOf("Cache-Control" to "no-store", "X-Content-Type-Options" to "nosniff"),
            ByteArrayInputStream(body),
        )
    }

    private fun readNotice(): ByteArray? = try {
        context.assets.open(ScreenSignIn.NOTICE_ASSET).use { it.readBytes() }
    } catch (_: IOException) {
        null
    }

    private fun denied() = WebResourceResponse(
        "text/plain", "utf-8", 403, "Denied",
        mapOf("Cache-Control" to "no-store"),
        ByteArrayInputStream(ByteArray(0)),
    )

    private fun deliver(page: WebView, script: String, gen: Int) {
        page.evaluateJavascript("try{$script}catch(e){false}") { result ->
            main.post {
                if (web === page && link.generation == gen) {
                    apply(link.viewerAccepted(gen, result == "true", now()))
                }
            }
        }
    }

    private fun setAccount(page: WebView, name: String, interactive: Boolean, gen: Int) {
        val arg = Json.write(name).replace("\u2028", "\\u2028").replace("\u2029", "\\u2029")
        page.evaluateJavascript("try{window.AppShareSignInAccount($arg,$interactive)===true}catch(e){false}") { result ->
            main.post {
                if (web === page && link.generation == gen) {
                    apply(link.accountAccepted(gen, result == "true"))
                }
            }
        }
    }

    private fun destroyPage() {
        val view = web ?: return
        web = null
        view.removeJavascriptInterface("AppShareSignIn")
        view.stopLoading()
        view.clearHistory()
        view.clearCache(true)
        @Suppress("DEPRECATION")
        view.clearFormData()
        (view.parent as? ViewGroup)?.removeView(view)
        attach(null)
        chrome(false)
        view.destroy()
    }

    private fun schedule() {
        if (ticking) return
        ticking = true
        main.postDelayed(tick, 500)
    }

    private fun stopTick() {
        ticking = false
        main.removeCallbacks(tick)
    }

    private fun now() = SystemClock.elapsedRealtime()

    private inner class Bridge(private val page: WebView, private val generation: Int) {
        private val slots = Semaphore(32)
        private val overloaded = AtomicBoolean(false)

        @JavascriptInterface
        fun postMessage(message: String) {
            val bounded = message.takeIf { it.length <= ScreenSignIn.MAX_JS_CHARS }
            if (!slots.tryAcquire()) {
                if (overloaded.compareAndSet(false, true)) main.post {
                    if (web === page && link.generation == generation) {
                        apply(link.reject(ScreenSignIn.Failure.BRIDGE_CAPACITY))
                    }
                }
                return
            }
            main.post {
                try {
                    if (web !== page || link.generation != generation || overloaded.get()) return@post
                    apply(if (bounded == null) link.reject(ScreenSignIn.Failure.PROTOCOL) else link.onJs(bounded, now()))
                } finally {
                    slots.release()
                }
            }
        }
    }

    private class LockedWeb(context: Context) : WebView(context) {
        override fun startActionMode(callback: ActionMode.Callback): ActionMode? = null
        override fun startActionMode(callback: ActionMode.Callback, type: Int): ActionMode? = null
    }
}
