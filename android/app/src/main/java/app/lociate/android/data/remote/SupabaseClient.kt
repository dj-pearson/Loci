package app.lociate.android.data.remote

import app.lociate.android.BuildConfig
import app.lociate.android.util.AppConstants
import app.lociate.android.util.CertificatePinning
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.FlowType
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.storage.Storage
import io.ktor.client.engine.okhttp.OkHttp
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.time.Duration.Companion.seconds
import okhttp3.OkHttpClient

/**
 * Supabase client singleton configured for the Lociate backend.
 * Shares the same PostgreSQL/PostGIS backend as the iOS app.
 *
 * The underlying Ktor engine is OkHttp so a `CertificatePinner` can be installed. It
 * reads its pins from BuildConfig; empty values turn pinning off for local development.
 */
@Singleton
class SupabaseClientProvider @Inject constructor(
    private val secureSessionManager: SecureSessionManager,
    private val secureCodeVerifierCache: SecureCodeVerifierCache
) {

    val client: SupabaseClient by lazy {
        createSupabaseClient(
            supabaseUrl = BuildConfig.SUPABASE_URL,
            supabaseKey = BuildConfig.SUPABASE_ANON_KEY,
        ) {
            // The default of ten seconds is too short for a recording on a slow connection.
            requestTimeout = AppConstants.READ_TIMEOUT_SECONDS.seconds
            httpEngine = OkHttp.create {
                preconfigured = OkHttpClient.Builder()
                    .certificatePinner(CertificatePinning.createCertificatePinner())
                    .build()
            }
            install(Auth) {
                // Session auto-refresh is handled by the SDK.
                sessionManager = secureSessionManager
                codeVerifierCache = secureCodeVerifierCache
                // PKCE: another app can claim the lociate:// scheme, but a code it
                // intercepts is useless without the verifier stored on this device.
                flowType = FlowType.PKCE
                scheme = AppConstants.AUTH_CALLBACK_SCHEME
                host = AppConstants.AUTH_CALLBACK_HOST
            }
            install(Postgrest)
            install(Storage)
        }
    }
}
