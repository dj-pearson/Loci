package app.lociate.android.service

import app.lociate.android.BuildConfig
import com.google.firebase.messaging.FirebaseMessaging
import java.io.IOException
import java.util.concurrent.ExecutionException
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.tasks.await

/** This phone's address with Firebase Cloud Messaging. */
interface PushTokens {
    /** False in a build without google-services.json, which then simply has no push. */
    val isAvailable: Boolean

    /** @throws IOException when Firebase or Play services cannot answer now. */
    suspend fun current(): String

    /** Makes the current token worthless, wherever it is still stored. */
    suspend fun delete()
}

@Singleton
class FirebasePushTokens @Inject constructor() : PushTokens {

    override val isAvailable: Boolean get() = BuildConfig.FCM_ENABLED

    override suspend fun current(): String = request { FirebaseMessaging.getInstance().token.await() }

    override suspend fun delete() {
        request { FirebaseMessaging.getInstance().deleteToken().await() }
    }

    private suspend fun <T> request(block: suspend () -> T): T = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: IOException) {
        throw e
    } catch (e: Exception) {
        // Firebase wraps what went wrong in several types, none of which can be acted on.
        val cause = (e as? ExecutionException)?.cause ?: e
        throw IOException("FCM: ${cause.javaClass.simpleName}")
    }
}
