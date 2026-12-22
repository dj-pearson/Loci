package app.lociate.android.util

import app.lociate.android.BuildConfig
import okhttp3.CertificatePinner
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Certificate pins for the app's own server (US-332).
 *
 * The pins are SPKI SHA-256 hashes from the build configuration; local.properties.example
 * says how to get them. They apply to the host of SUPABASE_URL, which is what every request
 * goes to: OkHttp silently ignores pins for any other host.
 */
object CertificatePinning {

    /**
     * Without a primary pin nothing is pinned, as on iOS. A release build with a primary
     * and no backup does not get this far; app/build.gradle.kts refuses it.
     */
    fun createCertificatePinner(
        serverUrl: String = BuildConfig.SUPABASE_URL,
        primaryPin: String = BuildConfig.CERT_PIN_HASH,
        backupPin: String = BuildConfig.CERT_BACKUP_PIN_HASH
    ): CertificatePinner {
        val builder = CertificatePinner.Builder()
        val host = serverUrl.toHttpUrlOrNull()?.host
        if (host != null && primaryPin.isNotEmpty()) {
            listOf(primaryPin, backupPin)
                .filter { it.isNotEmpty() }
                .forEach { builder.add(host, "sha256/$it") }
        }
        return builder.build()
    }
}
