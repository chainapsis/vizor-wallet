package com.keplr.vizor

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest
import io.flutter.plugin.common.EventChannel

// FlutterFragmentActivity: BiometricPrompt requires a FragmentActivity host.
class MainActivity : FlutterFragmentActivity() {
    private lateinit var deviceOwnerAuthHandler: DeviceOwnerAuthHandler
    private lateinit var sensitiveClipboardHandler: SensitiveClipboardHandler
    private var incomingUriChannel: MethodChannel? = null
    private val pendingIncomingUris = mutableListOf<String>()
    private var incomingUriDartReady = false

    /**
     * Replay guard for links and shares this activity record already
     * delivered, held as SHA-256 digests rather than the content itself.
     *
     * A Gift Card link carries a 24-word claim mnemonic in its fragment, and
     * saved instance state is written to disk by the system. The guard only
     * ever asks "have I seen this exact link before", which a digest answers
     * just as well as the plaintext.
     */
    private val consumedIncomingUriDigests = ArrayList<String>()

    /**
     * The link this activity record was created with, kept outside
     * [consumedIncomingUriDigests] so the bound can never evict it. Also a
     * digest, for the same reason.
     *
     * A task restore recreates the activity from its creating intent, so the
     * cold-start link is exactly the one most likely to be replayed — and, once
     * the user has opened enough later links, it is also the oldest entry in an
     * LRU that evicts from the front. Pinning it separately keeps the bound for
     * the onNewIntent links, which are re-deliverable by design.
     */
    private var launchIncomingUriDigest: String? = null

    private val sharedPaymentHandler = SharedPaymentHandler()

    /**
     * Numbers everything this activity takes in, links and shares alike, so
     * Dart can order a share against a link that came in on the other
     * channel while the share's image was still being copied. See
     * [SharedPaymentHandler].
     */
    private var intakeSequence = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        // Restored before super.onCreate: on a recreated activity super
        // re-attaches the Flutter fragment, which already runs
        // configureFlutterEngine and the capture guard below.
        consumedIncomingUriDigests.clear()
        savedInstanceState?.getStringArrayList(KEY_CONSUMED_INCOMING_URI_DIGESTS)?.let {
            consumedIncomingUriDigests.addAll(it)
        }
        launchIncomingUriDigest =
            savedInstanceState?.getString(KEY_LAUNCH_INCOMING_URI_DIGEST)
        // Links captured but not yet handed to Dart when the activity was
        // saved. A link is recorded as consumed at capture, so without this the
        // restore would recognise the creating intent as already delivered and
        // skip it, while the in-memory queue that still held it is gone —
        // a cold-start link opened just before the app was backgrounded would
        // simply disappear. Only `zcash:` links are restored; see
        // [onSaveInstanceState] for why an https link is dropped instead.
        pendingIncomingUris.clear()
        savedInstanceState?.getStringArrayList(KEY_PENDING_INCOMING_URIS)?.let {
            pendingIncomingUris.addAll(it.filter(::isSecretFreeIncomingUri))
        }
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        // Survives process death, so the recreated activity knows which of the
        // task's VIEW intents were already delivered. Digests only: the system
        // persists this bundle to disk, and a Gift Card link's fragment is a
        // bearer secret.
        outState.putStringArrayList(
            KEY_CONSUMED_INCOMING_URI_DIGESTS,
            ArrayList(consumedIncomingUriDigests)
        )
        outState.putString(KEY_LAUNCH_INCOMING_URI_DIGEST, launchIncomingUriDigest)
        // Undelivered links normally travel with the consumed record they were
        // already added to, so restoring one cannot lose the other. Only
        // `zcash:` links are persisted here, because they carry no secret; an
        // https Gift Card link that has not reached Dart yet is deliberately
        // dropped on process death rather than written to disk, and the user
        // re-taps it. The consumed digest for it stays, so the restore does not
        // replay a link that was already delivered.
        outState.putStringArrayList(
            KEY_PENDING_INCOMING_URIS,
            ArrayList(pendingIncomingUris.filter(::isSecretFreeIncomingUri))
        )
    }
    private lateinit var ledgerMobileHandler: LedgerMobileHandler

    // Registers its receiver and thermal listener on the application context,
    // which outlives this activity; a destroyed engine never cancels the stream.
    private var devicePowerHandler: DevicePowerHandler? = null
    private var screenFacingHandler: ScreenFacingHandler? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val appReviewHandler = AppReviewHandler(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AppReviewHandler.CHANNEL
        ).setMethodCallHandler { call, result -> appReviewHandler.handle(call, result) }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            HAPTICS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "success" -> result.success(performSendSuccessHaptic())
                "error" -> result.success(performErrorHaptic())
                "sendSuccess" -> result.success(performSendSuccessHaptic())
                "sendFailure" -> result.success(performSendFailureHaptic())
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NATIVE_STRINGS_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setLanguage" -> {
                    val tag = call.argument<String>("tag")
                    if (tag.isNullOrEmpty()) {
                        result.error("bad_args", "Expected tag argument.", null)
                    } else {
                        NativeStrings.setLanguage(applicationContext, tag)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val biometricUnlockHandler = BiometricUnlockHandler(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BiometricUnlockHandler.CHANNEL
        ).setMethodCallHandler { call, result ->
            biometricUnlockHandler.handle(call, result)
        }
        deviceOwnerAuthHandler = DeviceOwnerAuthHandler(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DeviceOwnerAuthHandler.CHANNEL
        ).setMethodCallHandler { call, result ->
            deviceOwnerAuthHandler.handle(call, result)
        }
        sensitiveClipboardHandler = SensitiveClipboardHandler(this)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SensitiveClipboardHandler.CHANNEL
        ).setMethodCallHandler { call, result ->
            sensitiveClipboardHandler.handle(call, result)
        }
        ledgerMobileHandler = LedgerMobileHandler(this)
        val pairingChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.zcash.wallet/ledger_mobile/pairing"
        )
        ledgerMobileHandler.onPairingInvalid = { connectionId ->
            pairingChannel.invokeMethod("pairingInvalid", mapOf("connectionId" to connectionId))
        }
        val signingProgressChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.zcash.wallet/ledger_mobile/signing_progress"
        )
        ledgerMobileHandler.onSigningProgress = { requestId, phase ->
            signingProgressChannel.invokeMethod("progress", mapOf("requestId" to requestId, "phase" to phase))
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LedgerMobileHandler.METHOD_CHANNEL
        ).setMethodCallHandler { call, result ->
            ledgerMobileHandler.handle(call, result)
        }
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            LedgerMobileHandler.EVENT_CHANNEL
        ).setStreamHandler(ledgerMobileHandler)
        devicePowerHandler?.onCancel(null)
        val powerHandler = DevicePowerHandler(applicationContext)
        devicePowerHandler = powerHandler
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_POWER_CHANNEL
        ).setStreamHandler(powerHandler)
        screenFacingHandler?.onCancel(null)
        val facingHandler = ScreenFacingHandler(applicationContext)
        screenFacingHandler = facingHandler
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SCREEN_FACING_CHANNEL
        ).setStreamHandler(facingHandler)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CAMERA_PERMISSION_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "openSettings" -> result.success(openAppSettings())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PRIVACY_SHIELD_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSensitiveContentVisible" -> {
                    val visible = (call.arguments as? Map<*, *>)?.get("visible") as? Boolean
                    if (visible == null) {
                        result.error("bad_args", "Expected visible argument.", null)
                    } else {
                        setSensitiveContentVisible(visible)
                        result.success(null)
                    }
                }
                "setAccessibilityDataSensitive" -> {
                    val sensitive = (call.arguments as? Map<*, *>)?.get("sensitive") as? Boolean
                    if (sensitive == null) {
                        result.error("bad_args", "Expected sensitive argument.", null)
                    } else {
                        result.success(
                            mapOf("applied" to setAccessibilityDataSensitive(sensitive))
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SCREEN_AWAKE_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setEnabled" -> {
                    val enabled = (call.arguments as? Map<*, *>)?.get("enabled") as? Boolean
                    if (enabled == null) {
                        result.error("bad_args", "Expected enabled argument.", null)
                    } else {
                        setScreenAwakeEnabled(enabled)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        incomingUriChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            INCOMING_URI_CHANNEL
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePendingUris" -> {
                        val uris = pendingIncomingUris.toList()
                        pendingIncomingUris.clear()
                        result.success(uris)
                    }
                    "ready" -> {
                        incomingUriDartReady = true
                        flushPendingIncomingUris()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        sharedPaymentHandler.attach(flutterEngine.dartExecutor.binaryMessenger, this)
        // A link or share that cold-starts Vizor arrives as the launch intent,
        // which a task restore hands back again; see captureIncomingIntent.
        captureIncomingIntent(intent, isLaunchIntent = true)
    }

    /** REJECT is the platform's error haptic; older APIs report
     *  unhandled so Dart falls back to its own pattern. */
    private fun performErrorHaptic(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return false
        }
        return window.decorView.performHapticFeedback(
            HapticFeedbackConstants.REJECT
        )
    }

    private fun performSendSuccessHaptic(): Boolean {
        val feedbackConstant = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.CONFIRM
        } else {
            HapticFeedbackConstants.VIRTUAL_KEY
        }
        return window.decorView.performHapticFeedback(feedbackConstant)
    }

    private fun performSendFailureHaptic(): Boolean {
        val feedbackConstant = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.REJECT
        } else {
            HapticFeedbackConstants.LONG_PRESS
        }
        return window.decorView.performHapticFeedback(feedbackConstant)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (
            ::deviceOwnerAuthHandler.isInitialized &&
            deviceOwnerAuthHandler.onActivityResult(requestCode, resultCode)
        ) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onResume() {
        super.onResume()
        if (::sensitiveClipboardHandler.isInitialized) {
            sensitiveClipboardHandler.retryExpiredClear()
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // Android 10+ only lets the focused app read the clipboard, and
        // `onResume` runs before focus is granted. Without this hook the
        // expiry retry would keep reading a clipboard the system refuses to
        // show us, and an expired secret copied before Vizor went to the
        // background would never be cleared.
        if (hasFocus && ::sensitiveClipboardHandler.isInitialized) {
            sensitiveClipboardHandler.retryExpiredClear()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // singleTop launchMode: a link tapped, or content shared, while Vizor
        // is already running is delivered here instead of through a fresh
        // launch intent.
        setIntent(intent)
        // Not checked against the replay guard: tapping the same link again
        // is a deliberate user action and must be delivered again. It is still
        // recorded as consumed; setIntent() only rewrites this process's copy,
        // so a restore after process death may hand back either this intent
        // or the one that created the activity record.
        captureIncomingIntent(intent)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (
            ::ledgerMobileHandler.isInitialized &&
            ledgerMobileHandler.onRequestPermissionsResult(requestCode, grantResults)
        ) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        if (::ledgerMobileHandler.isInitialized) ledgerMobileHandler.close()
        devicePowerHandler?.onCancel(null)
        devicePowerHandler = null
        screenFacingHandler?.onCancel(null)
        screenFacingHandler = null
        sharedPaymentHandler.close()
        super.onDestroy()
    }

    private fun openAppSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", packageName, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun setSensitiveContentVisible(visible: Boolean) {
        if (visible) {
            window.setFlags(
                WindowManager.LayoutParams.FLAG_SECURE,
                WindowManager.LayoutParams.FLAG_SECURE
            )
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    /**
     * Limits the window's accessibility content and events to services that
     * declare isAccessibilityTool (TalkBack and other assistive tools) while
     * a secret is on screen. Returns whether the window is now protected;
     * Android 13 and earlier have no such flag, so Dart hides the secret's
     * semantics there instead.
     */
    private fun setAccessibilityDataSensitive(sensitive: Boolean): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return false
        window.decorView.setAccessibilityDataSensitive(
            if (sensitive) {
                View.ACCESSIBILITY_DATA_SENSITIVE_YES
            } else {
                View.ACCESSIBILITY_DATA_SENSITIVE_AUTO
            }
        )
        return sensitive
    }

    private fun setScreenAwakeEnabled(enabled: Boolean) {
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    /**
     * Whether [data] is a link this app takes in: a ZIP-321 `zcash:` payment
     * link, or a verified HTTPS link on the deeplink host with no userinfo and
     * no explicit port. One predicate for both kinds, so the two intent-filters
     * in the manifest and this capture never disagree about what is accepted.
     */
    private fun acceptsIncomingUri(data: Uri): Boolean {
        val scheme = data.scheme ?: return false
        if ("zcash".equals(scheme, ignoreCase = true)) return true
        return "https".equals(scheme, ignoreCase = true) &&
            DEEPLINK_HOST.equals(data.host, ignoreCase = true) &&
            data.userInfo == null &&
            data.port == -1
    }

    /**
     * What an intent brings in, parsed once: a link this app takes, or a
     * share. [key] is the one string the replay guard digests.
     */
    private sealed class Incoming(val key: String) {
        class Link(val rawUri: String) : Incoming(rawUri)
        class Share(val share: SharedPaymentHandler.Share) : Incoming(share.key)
    }

    private fun parseIncoming(intent: Intent): Incoming? =
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.takeIf(::acceptsIncomingUri)?.let {
                Incoming.Link(intent.dataString ?: it.toString())
            }
            Intent.ACTION_SEND -> sharedPaymentHandler.parse(intent)?.let(Incoming::Share)
            else -> null
        }

    /**
     * Queues what [intent] brings in and records it as delivered.
     *
     * The creating intent is checked against the replay guard first. Restoring
     * the task after the process was killed recreates the activity with that
     * intent (NEW_TASK only, no LAUNCHED_FROM_HISTORY), which replayed the
     * link. Saved state keeps every consumed digest, not just the last one,
     * because after cold-starting on link A and receiving link B through
     * onNewIntent the restore may hand back either A or B, and both were
     * already delivered. The creating intent is checked against its own pinned
     * digest as well, because the bounded set can evict it.
     *
     * Recorded only once it is actually queued: a link or share the caps
     * refused was never delivered, so a restore must stay free to replay it.
     * The creating intent is what a restore hands back, so it is pinned rather
     * than added to the set the bound trims.
     */
    private fun captureIncomingIntent(intent: Intent?, isLaunchIntent: Boolean = false) {
        if (intent == null) return
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        val incoming = parseIncoming(intent) ?: return
        val digest = incomingUriDigest(incoming.key)
        if (isLaunchIntent &&
            (digest == launchIncomingUriDigest || digest in consumedIncomingUriDigests)
        ) {
            // Delivered before this process; the restore handed the intent
            // back with its text, which has no business staying in memory.
            if (incoming is Incoming.Share && incoming.share is SharedPaymentHandler.Share.Text) {
                clearSharedText(intent)
            }
            return
        }
        val seq = intakeSequence + 1
        val queued = when (incoming) {
            is Incoming.Link -> queueIncomingUri(incoming.rawUri).also { queued ->
                if (queued) sharedPaymentHandler.noteLink(seq)
            }
            // Shared text can be a Gift Card link, so once it is queued this
            // process's copy of the intent keeps none of it. The guard is the
            // digest, so a restore handing back an intent without the text
            // delivers nothing rather than something twice.
            is Incoming.Share -> sharedPaymentHandler.capture(incoming.share, seq).also { captured ->
                if (captured && incoming.share is SharedPaymentHandler.Share.Text) clearSharedText(intent)
            }
        }
        if (!queued) return
        intakeSequence = seq
        if (isLaunchIntent) {
            launchIncomingUriDigest = digest
        } else {
            rememberConsumedDigest(digest)
        }
    }

    /**
     * Strips the shared text from this process's copy of [intent]: the text
     * extra, the HTML one, and the clip the system fills from both when it
     * dispatches a share.
     */
    private fun clearSharedText(intent: Intent) {
        intent.removeExtra(Intent.EXTRA_TEXT)
        intent.removeExtra(Intent.EXTRA_HTML_TEXT)
        intent.clipData = null
    }

    /** Queues [rawUri] for Dart. Returns false when a cap refused it. */
    private fun queueIncomingUri(rawUri: String): Boolean {
        // Memory bound only. A link that is merely too big for Dart to parse
        // still travels, so Dart can say so; see [MAX_INCOMING_URI_BYTES].
        if (rawUri.length > MAX_INCOMING_URI_BYTES) return false
        if (rawUri.toByteArray(Charsets.UTF_8).size > MAX_INCOMING_URI_BYTES) return false
        if (rawUri in pendingIncomingUris) return false
        if (pendingIncomingUris.size >= MAX_PENDING_INCOMING_URIS) return false
        pendingIncomingUris.add(rawUri)
        flushPendingIncomingUris()
        return true
    }

    /**
     * Newest last, deduped, bounded so a long-lived task's saved state stays
     * small. Only onNewIntent links live here; the launch link is pinned in
     * [launchIncomingUriDigest], because it is the oldest entry and the one a
     * restore replays, so trimming from the front would drop exactly the wrong
     * one.
     */
    private fun rememberConsumedDigest(digest: String) {
        consumedIncomingUriDigests.remove(digest)
        consumedIncomingUriDigests.add(digest)
        while (consumedIncomingUriDigests.size > MAX_CONSUMED_INCOMING_URIS) {
            consumedIncomingUriDigests.removeAt(0)
        }
    }

    /**
     * Whether this link may be written to disk. A ZIP-321 `zcash:` request
     * carries no bearer secret; an https deeplink can carry a Gift Card claim
     * mnemonic in its fragment and never leaves memory.
     */
    private fun isSecretFreeIncomingUri(uri: String): Boolean {
        val scheme = runCatching { Uri.parse(uri).scheme }.getOrNull() ?: return false
        return "zcash".equals(scheme, ignoreCase = true)
    }

    private fun incomingUriDigest(uri: String): String {
        val bytes = MessageDigest.getInstance("SHA-256")
            .digest(uri.toByteArray(Charsets.UTF_8))
        return bytes.joinToString("") { "%02x".format(it) }
    }

    private fun flushPendingIncomingUris() {
        if (!incomingUriDartReady || pendingIncomingUris.isEmpty()) return
        val channel = incomingUriChannel ?: return
        val uris = pendingIncomingUris.toList()
        pendingIncomingUris.clear()
        channel.invokeMethod("onUris", uris)
    }

    companion object {
        private const val CAMERA_PERMISSION_CHANNEL = "com.zcash.wallet/camera_permission"
        private const val DEVICE_POWER_CHANNEL = "com.zcash.wallet/device_power"
        private const val HAPTICS_CHANNEL = "com.zcash.wallet/haptics"
        private const val NATIVE_STRINGS_CHANNEL = "com.zcash.wallet/native_strings"
        private const val PRIVACY_SHIELD_CHANNEL = "com.zcash.wallet/privacy_shield"
        private const val SCREEN_AWAKE_CHANNEL = "com.zcash.wallet/screen_awake"
        private const val SCREEN_FACING_CHANNEL = "com.zcash.wallet/screen_facing"
        private const val INCOMING_URI_CHANNEL = "com.zcash.wallet/payment_uri"
        private val DEEPLINK_HOST = BuildConfig.VIZOR_DEEPLINK_HOST
        /**
         * Sanity ceiling, set far above every link this app actually accepts.
         *
         * Dart owns the real size limits -- `VizorPaymentLink.maxEncodedLength`
         * and `kMaxPaymentUriLength`, both 16 KB -- and rejects an oversize
         * link with a message the user can read. Capping here at those same
         * 16 KB dropped exactly the links Dart had copy for, in silence, so the
         * rejection never rendered. Forward anything up to this bound and let
         * Dart explain; the bound exists only so a pathological
         * multi-megabyte intent still cannot sit in the queue.
         */
        private const val MAX_INCOMING_URI_BYTES = 64 * 1024
        private const val MAX_PENDING_INCOMING_URIS = 16
        private const val KEY_CONSUMED_INCOMING_URI_DIGESTS =
            "vizor.consumedIncomingUriDigests"
        private const val KEY_LAUNCH_INCOMING_URI_DIGEST =
            "vizor.launchIncomingUriDigest"
        private const val KEY_PENDING_INCOMING_URIS = "vizor.pendingIncomingUris"
        private const val MAX_CONSUMED_INCOMING_URIS = 8
    }
}
