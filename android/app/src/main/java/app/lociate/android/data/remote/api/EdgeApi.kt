package app.lociate.android.data.remote.api

import app.lociate.android.BuildConfig
import app.lociate.android.data.remote.SupabaseClientProvider
import io.github.jan.supabase.annotations.SupabaseInternal
import io.github.jan.supabase.auth.auth
import io.ktor.client.request.bearerAuth
import io.ktor.client.request.setBody
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.HttpMethod
import io.ktor.http.contentType
import io.ktor.http.isSuccess
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** The edge service's routes: invites, share notices and account deletion. */
interface EdgeApi {
    /**
     * @param path under `functions/v1/`.
     * @throws ApiException with the route's `error` as its code.
     */
    suspend fun post(path: String, body: Map<String, String> = emptyMap()): JsonObject
}

@Singleton
class SupabaseEdgeApi @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val session: RemoteSession
) : EdgeApi {

    @OptIn(SupabaseInternal::class)
    override suspend fun post(path: String, body: Map<String, String>): JsonObject = apiCall {
        session.authId() ?: throw ApiException(ApiFailure.SESSION_ENDED)
        val client = supabaseProvider.client
        val token = client.auth.currentAccessTokenOrNull()
            ?: throw ApiException(ApiFailure.SESSION_ENDED)

        val response = client.httpClient.request(
            "${BuildConfig.SUPABASE_URL.trimEnd('/')}/functions/v1/$path"
        ) {
            method = HttpMethod.Post
            bearerAuth(token)
            contentType(ContentType.Application.Json)
            setBody(Json.encodeToString(body))
        }
        val text = response.bodyAsText()
        if (!response.status.isSuccess()) throw edgeFailure(response.status.value, text)
        if (text.isBlank()) JsonObject(emptyMap()) else Json.parseToJsonElement(text).jsonObject
    }

    companion object {
        /** Branches on `error`, never on `message`, which may be reworded at any time. */
        internal fun edgeFailure(status: Int, body: String): ApiException {
            val code = try {
                Json.parseToJsonElement(body).jsonObject["error"]?.jsonPrimitive?.contentOrNull
            } catch (e: SerializationException) {
                null
            } catch (e: IllegalArgumentException) {
                null
            }
            val failure = when (code) {
                // Not ours, so a gateway in front of the service answered.
                null -> statusFailure(status)
                "unauthorized" -> ApiFailure.SESSION_ENDED
                "rate_limited" -> ApiFailure.RATE_LIMITED
                "internal_error" -> ApiFailure.SERVER
                else -> ApiFailure.REFUSED
            }
            return ApiException(failure, code)
        }
    }
}
