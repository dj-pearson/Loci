package app.lociate.android.util

import android.content.Intent
import android.net.Uri
import timber.log.Timber

/**
 * Validates deep-link URIs to prevent intent injection attacks.
 * Only allows known schemes and hosts.
 */
object DeepLinkValidator {

    /**
     * US-203: the manifest declared `lociate://locus` while this validator only
     * accepted `loci://locus`, so every deep link the app could actually receive
     * was rejected. Both custom schemes are now accepted — `lociate` canonical,
     * `loci` for parity with links already emitted by the iOS widget — alongside
     * https App Links.
     */
    private const val CANONICAL_SCHEME = "lociate"
    private val CUSTOM_SCHEMES = setOf(CANONICAL_SCHEME, "loci")
    private const val HTTPS_SCHEME = "https"
    private const val HOST_LOCUS = "locus"

    /** Hosts permitted for https App Links; must match web/public/.well-known/assetlinks.json. */
    private val APP_LINK_HOSTS = setOf("lociate.app", "www.lociate.app")

    /** Path prefixes permitted for https App Links; must match the AASA paths. */
    private val APP_LINK_PATH_PREFIXES = setOf("locus", "open")

    /** Set on notification intents, which carry the id instead of a URI. */
    const val EXTRA_LOCUS_ID = "locus_id"
    private const val HOST_PAYWALL = "paywall"

    /** Where a tap from outside the app leads. */
    sealed interface Destination {
        data class Locus(val id: String) : Destination

        /** It pointed at a note, but not at one that can exist. */
        data object UnknownLocus : Destination
        data object Paywall : Destination
    }

    /**
     * Decides what an intent opens (US-322). Null means nothing in particular.
     *
     * A link to a note with a malformed id still leads somewhere, so the user is told the
     * note was not found; the malformed text itself goes no further than this.
     */
    fun resolve(intent: Intent?): Destination? {
        if (intent == null) return null
        extractLocusId(intent)?.let { return Destination.Locus(it) }
        val uri = intent.data
        return when {
            intent.hasExtra(EXTRA_LOCUS_ID) -> Destination.UnknownLocus
            uri == null -> null
            // Only our own widget sends this. The manifest does not offer it to browsers.
            uri.scheme == CANONICAL_SCHEME && uri.host == HOST_PAYWALL -> Destination.Paywall
            uri.scheme in CUSTOM_SCHEMES && uri.host == HOST_LOCUS -> Destination.UnknownLocus
            uri.scheme == HTTPS_SCHEME && uri.host in APP_LINK_HOSTS &&
                uri.pathSegments.firstOrNull() in APP_LINK_PATH_PREFIXES -> Destination.UnknownLocus
            else -> null
        }
    }

    /**
     * Validates and extracts a locus ID from a deep-link intent.
     * Returns null if the intent is not a valid Lociate deep-link.
     */
    fun extractLocusId(intent: Intent?): String? {
        if (intent == null) return null

        // Check for explicit extra first (from notification PendingIntent)
        intent.getStringExtra(EXTRA_LOCUS_ID)?.let { id ->
            if (isValidUuid(id)) return id
        }

        // Check for deep-link URI
        val uri = intent.data ?: return null
        return extractLocusIdFromUri(uri)
    }

    /**
     * Validates a deep-link URI and extracts the locus ID.
     */
    fun extractLocusIdFromUri(uri: Uri): String? {
        val locusId = when (uri.scheme) {
            in CUSTOM_SCHEMES -> {
                if (uri.host != HOST_LOCUS) {
                    Timber.w("Rejected deep-link with unknown host: ${uri.host}")
                    return null
                }
                uri.lastPathSegment
            }

            HTTPS_SCHEME -> {
                if (uri.host !in APP_LINK_HOSTS) {
                    Timber.w("Rejected App Link with unknown host: ${uri.host}")
                    return null
                }
                val segments = uri.pathSegments
                if (segments.size < 2 || segments[0] !in APP_LINK_PATH_PREFIXES) {
                    Timber.w("Rejected App Link with unexpected path: ${uri.path}")
                    return null
                }
                segments[1]
            }

            else -> {
                Timber.w("Rejected deep-link with unknown scheme: ${uri.scheme}")
                return null
            }
        }

        // The UUID check is the injection guard: it runs on every accepted route.
        if (locusId == null || !isValidUuid(locusId)) {
            Timber.w("Rejected deep-link with invalid locus ID: $locusId")
            return null
        }

        return locusId
    }

    /**
     * Reads the redirect GoTrue sends after an e-mail link (US-312).
     *
     * Returns null when the URI is not an auth callback. Failures can arrive in the
     * query or in the fragment depending on where GoTrue gave up, so anything without a
     * well-formed code is reported as [AuthCallback.Failed].
     */
    fun parseAuthCallback(uri: Uri?): AuthCallback? {
        if (uri?.scheme != AppConstants.AUTH_CALLBACK_SCHEME ||
            uri.host != AppConstants.AUTH_CALLBACK_HOST
        ) {
            return null
        }
        val code = uri.getQueryParameter("code")
        return if (code != null && AUTH_CODE.matches(code)) {
            AuthCallback.Code(code)
        } else {
            AuthCallback.Failed
        }
    }

    sealed interface AuthCallback {
        class Code(val value: String) : AuthCallback
        data object Failed : AuthCallback
    }

    private val AUTH_CODE = Regex("^[A-Za-z0-9_-]{8,128}$")

    /**
     * Validates that a string is a valid UUID format.
     * Prevents path traversal and injection via malformed IDs.
     */
    private fun isValidUuid(value: String): Boolean {
        return value.matches(
            Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
        )
    }
}
