package com.keplr.vizor

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

/**
 * Reports which installer placed this app and which certificate signed it,
 * for the hidden support diagnostics screen. A modified APK can report
 * anything about itself, so this is support evidence, not proof of
 * authenticity.
 */
class InstallIntegrityHandler(private val context: Context) {
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "read" -> result.success(runCatching { read() }.getOrElse {
                mapOf("error" to it::class.java.simpleName)
            })
            else -> result.notImplemented()
        }
    }

    private fun read(): Map<String, Any?> {
        val pm = context.packageManager
        val name = context.packageName
        val values = mutableMapOf<String, Any?>()
        // minSdk is 30, so getInstallSourceInfo is always available.
        val source = pm.getInstallSourceInfo(name)
        values["installingPackage"] = source.installingPackageName
        values["initiatingPackage"] = source.initiatingPackageName
        values["originatingPackage"] = source.originatingPackageName
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            values["packageSource"] = packageSourceName(source.packageSource)
        }
        val info = pm.getPackageInfo(name, PackageManager.GET_SIGNING_CERTIFICATES)
        val signing = info.signingInfo
        val signers = when {
            signing == null -> emptyArray()
            signing.hasMultipleSigners() -> signing.apkContentsSigners
            else -> signing.signingCertificateHistory
        }
        values["signingCertificates"] = signers.map { certificateFingerprint(it.toByteArray()) }
        values["firstInstallTime"] = info.firstInstallTime
        values["lastUpdateTime"] = info.lastUpdateTime
        values["debuggable"] =
            (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        return values
    }

    companion object {
        const val CHANNEL = "com.zcash.wallet/install_integrity"

        /** SHA-256 in the colon-separated form Play Console and AppVerifier show. */
        fun certificateFingerprint(certificate: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(certificate)
                .joinToString(":") { "%02X".format(it.toInt() and 0xFF) }

        fun packageSourceName(source: Int): String = when (source) {
            PackageInstaller.PACKAGE_SOURCE_OTHER -> "other"
            PackageInstaller.PACKAGE_SOURCE_STORE -> "store"
            PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE -> "local_file"
            PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE -> "downloaded_file"
            else -> "unspecified"
        }
    }
}
