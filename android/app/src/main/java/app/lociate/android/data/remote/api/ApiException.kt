package app.lociate.android.data.remote.api

import io.github.jan.supabase.exceptions.NotFoundRestException
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.postgrest.exception.PostgrestRestException
import io.ktor.http.HttpStatusCode
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.SerializationException
import timber.log.Timber

/** Why the server did not do what was asked, in terms the callers act on. */
enum class ApiFailure {
    /** Nothing arrived. Worth repeating as soon as there is a connection. */
    OFFLINE,
    SESSION_ENDED,

    /** The free plan's note limit. */
    TIER_LIMIT,

    /** Row level security refused the write: usually a household the user has left. */
    NOT_ALLOWED,

    /** The app sent something the schema does not accept. Repeating it cannot help. */
    INVALID,
    NOT_FOUND,
    RATE_LIMITED,

    /** A refusal the server explains with [ApiException.code]. */
    REFUSED,
    SERVER
}

/**
 * Carries no SDK message or cause, because those include request headers.
 *
 * @property code the edge service's `error`, or the `hint` of a database function. Both are
 *   part of docs/API_CONTRACT.md; the texts beside them are not.
 */
class ApiException(val failure: ApiFailure, val code: String? = null) :
    Exception(listOfNotNull(failure.name, code).joinToString(" "))

/** Runs a request and turns everything that can go wrong with it into an [ApiException]. */
internal suspend fun <T> apiCall(block: suspend () -> T): T = try {
    block()
} catch (e: CancellationException) {
    throw e
} catch (e: ApiException) {
    throw e
} catch (e: PostgrestRestException) {
    throw ApiException(postgrestFailure(e.code, e.hint, e.statusCode), e.hint)
} catch (e: NotFoundRestException) {
    throw ApiException(ApiFailure.NOT_FOUND)
} catch (e: RestException) {
    throw ApiException(statusFailure(e.statusCode))
} catch (e: IOException) {
    throw ApiException(ApiFailure.OFFLINE)
} catch (e: SerializationException) {
    // A captive portal or a proxy's error page, for example.
    Timber.w("Unreadable response (${e.javaClass.simpleName})")
    throw ApiException(ApiFailure.SERVER)
}

internal fun postgrestFailure(code: String?, hint: String?, status: Int): ApiFailure = when {
    code == "P0001" && hint == "tier_limit" -> ApiFailure.TIER_LIMIT
    code == "P0001" -> ApiFailure.REFUSED
    code == "42501" -> ApiFailure.NOT_ALLOWED
    code?.startsWith("22") == true || code?.startsWith("23") == true -> ApiFailure.INVALID
    // Only the generated-column error of this class is about the payload.
    code == "428C9" -> ApiFailure.INVALID
    code == "PGRST301" || code == "PGRST302" || code == "PGRST303" -> ApiFailure.SESSION_ENDED
    else -> statusFailure(status)
}

internal fun statusFailure(status: Int): ApiFailure = when (status) {
    HttpStatusCode.Unauthorized.value -> ApiFailure.SESSION_ENDED
    HttpStatusCode.NotFound.value -> ApiFailure.NOT_FOUND
    HttpStatusCode.TooManyRequests.value -> ApiFailure.RATE_LIMITED
    else -> ApiFailure.SERVER
}
