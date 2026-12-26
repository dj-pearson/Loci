package app.lociate.android.util

import android.app.KeyguardManager
import android.content.Context
import android.content.SharedPreferences
import androidx.annotation.WorkerThread
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKeys
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import timber.log.Timber

/**
 * Encrypted key-value storage for the session, the lock setting and the last position.
 *
 * US-313: a Keystore failure used to fall back to a plain preferences file without
 * telling anyone. Now the encrypted file is recreated once, and if that fails too the
 * values live in memory for this process: the app stays usable, signed out, and nothing
 * sensitive is written in the clear.
 */
class SecurePreferences internal constructor(private val files: SecureStoreFiles) {

    constructor(context: Context) : this(AndroidSecureStoreFiles(context))

    enum class StorageState { ENCRYPTED, RECREATED, MEMORY_ONLY }

    private val memory = ConcurrentHashMap<String, Any>()
    private val prefs: SharedPreferences?

    val storageState: StorageState

    /**
     * Why the encrypted store could not be opened. Held here because this object is
     * created during injection, before crash reporting is running.
     */
    val openFailure: Exception?

    init {
        var failure: Exception? = null
        // A marker from an earlier launch means that loss has still not been answered for.
        var hadData = files.wasReset()
        var opened = try {
            files.open()
        } catch (e: Exception) {
            Timber.e(e, "Encrypted preferences could not be opened")
            failure = e
            hadData = hadData || files.exists()
            null
        }

        if (failure != null) {
            opened = try {
                files.delete()
                files.open()
            } catch (e: Exception) {
                Timber.e(e, "Encrypted preferences could not be recreated; keeping values in memory")
                failure = e
                null
            }
        }

        prefs = opened
        openFailure = failure
        storageState = when {
            failure == null -> StorageState.ENCRYPTED
            opened != null -> StorageState.RECREATED
            else -> StorageState.MEMORY_ONLY
        }
        if (hadData) failClosed()
        if (opened != null) files.clearResetMarker()
    }

    /**
     * The lost file may have held "the app lock is on" and a run of failed sign-ins.
     * Neither can be read back, so assume both: lock the app if this device can unlock
     * it again, and make password sign-in wait.
     */
    private fun failClosed() {
        val resetAtMs = files.markReset()
        if (files.isDeviceSecure()) putBoolean(KEY_BIOMETRIC_ENABLED, true)
        putLong(KEY_STORE_RESET_AT, resetAtMs)
    }

    fun putString(key: String, value: String) = put(key, value) { putString(key, value) }

    /** On the disk when this returns, for what has to survive the app being closed right after. */
    @WorkerThread
    fun putStringNow(key: String, value: String) {
        if (prefs != null) prefs.edit().putString(key, value).commit() else memory[key] = value
    }

    fun getString(key: String, default: String? = null): String? =
        if (prefs != null) prefs.getString(key, default) else memory[key] as? String ?: default

    fun putLong(key: String, value: Long) = put(key, value) { putLong(key, value) }

    fun getLong(key: String, default: Long = 0): Long =
        if (prefs != null) prefs.getLong(key, default) else memory[key] as? Long ?: default

    fun putBoolean(key: String, value: Boolean) = put(key, value) { putBoolean(key, value) }

    fun getBoolean(key: String, default: Boolean = false): Boolean =
        if (prefs != null) prefs.getBoolean(key, default) else memory[key] as? Boolean ?: default

    fun putInt(key: String, value: Int) = put(key, value) { putInt(key, value) }

    fun getInt(key: String, default: Int = 0): Int =
        if (prefs != null) prefs.getInt(key, default) else memory[key] as? Int ?: default

    fun remove(key: String) {
        if (prefs != null) prefs.edit().remove(key).apply() else memory.remove(key)
    }

    fun clear() {
        if (prefs != null) prefs.edit().clear().apply() else memory.clear()
    }

    /** Removes everything else in one step, so no crash can take a kept value along. */
    fun clearExcept(kept: Set<String>) {
        if (prefs == null) {
            memory.keys.retainAll(kept)
            return
        }
        val editor = prefs.edit()
        (prefs.all.keys - kept).forEach { editor.remove(it) }
        editor.apply()
    }

    private fun put(key: String, value: Any, write: SharedPreferences.Editor.() -> Unit) {
        if (prefs != null) prefs.edit().apply(write).apply() else memory[key] = value
    }

    companion object {
        /** The serialized Supabase session, tokens included. */
        const val KEY_SESSION = "auth_session"

        /** PKCE verifier for the e-mail link the user has been sent but not opened yet. */
        const val KEY_CODE_VERIFIER = "auth_code_verifier"

        /** Which kind of e-mail link [KEY_CODE_VERIFIER] belongs to. */
        const val KEY_PENDING_EMAIL_LINK = "auth_pending_email_link"
        const val KEY_USER_ID = "user_id"
        const val KEY_LAST_ACTIVITY = "last_activity"
        const val KEY_ONBOARDING_COMPLETED = "onboarding_completed"
        const val KEY_REMINDERS_OFFERED = "reminders_offered"
        const val KEY_BIOMETRIC_ENABLED = "biometric_enabled"

        /** When the encrypted store was lost, or absent if it never was. */
        const val KEY_STORE_RESET_AT = "store_reset_at"
    }
}

/** The file operations behind [SecurePreferences], separate so a failing Keystore can be simulated. */
internal interface SecureStoreFiles {
    /** Throws when the Keystore or the file is unusable. */
    fun open(): SharedPreferences
    fun exists(): Boolean
    fun delete()

    /** True when an earlier launch lost the store and has not been able to open one since. */
    fun wasReset(): Boolean

    /** Records the loss, keeping the time of the first one. Returns that time. */
    fun markReset(): Long
    fun clearResetMarker()
    fun isDeviceSecure(): Boolean
}

private class AndroidSecureStoreFiles(private val context: Context) : SecureStoreFiles {

    /** Empty on purpose: its existence and modification time are the whole message. */
    private val marker = File(context.noBackupFilesDir, "secure_store_reset")

    override fun open(): SharedPreferences = EncryptedSharedPreferences.create(
        FILE_NAME,
        MasterKeys.getOrCreate(MasterKeys.AES256_GCM_SPEC),
        context,
        EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
        EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
    )

    override fun exists(): Boolean =
        File(context.applicationInfo.dataDir, "shared_prefs/$FILE_NAME.xml").exists()

    override fun delete() {
        context.deleteSharedPreferences(FILE_NAME)
    }

    override fun wasReset(): Boolean = marker.exists()

    override fun markReset(): Long {
        try {
            marker.createNewFile()
        } catch (e: java.io.IOException) {
            Timber.w(e, "Could not record the secure store reset")
        }
        return marker.lastModified().takeIf { it > 0 } ?: System.currentTimeMillis()
    }

    override fun clearResetMarker() {
        marker.delete()
    }

    override fun isDeviceSecure(): Boolean =
        context.getSystemService(KeyguardManager::class.java)?.isDeviceSecure == true

    private companion object {
        const val FILE_NAME = "loci_secure_prefs"
    }
}
