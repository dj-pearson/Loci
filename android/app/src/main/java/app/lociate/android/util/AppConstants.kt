package app.lociate.android.util

object AppConstants {
    // Web pages
    const val TERMS_URL = "https://lociate.app/terms"
    const val PRIVACY_URL = "https://lociate.app/privacy"
    const val SUPPORT_URL = "https://lociate.app/support"
    const val MANAGE_SUBSCRIPTION_URL =
        "https://play.google.com/store/account/subscriptions?package=app.lociate.android"

    // Geofencing
    const val MAX_GEOFENCES = 100 // Android limit (vs iOS 20)
    const val GEOFENCE_RADIUS_METERS = 100f

    /** One slot is kept for the fence that notices when the user has moved away. */
    const val MAX_NOTE_GEOFENCES = MAX_GEOFENCES - 1

    /** The user is still standing where they recorded it. */
    const val NEW_NOTE_QUIET_MS = 30 * 60 * 1000L

    /** Walking in and out of the same place all day should not ring each time. */
    const val REMINDER_COOLDOWN_MS = 4 * 60 * 60 * 1000L

    // Audio format
    const val AUDIO_SAMPLE_RATE = 44100
    const val AUDIO_BIT_RATE = 64000 // 64kbps mono M4A/AAC
    const val AUDIO_CHANNELS = 1

    /** Same five minutes as iOS `maxRecordingDurationSeconds`. */
    const val MAX_RECORDING_MS = 300_000

    // Household
    const val INVITE_CODE_LENGTH = 6
    const val INVITE_EXPIRY_HOURS = 48

    // Session
    const val SESSION_EXPIRY_DAYS = 30
    const val SESSION_ACTIVITY_THROTTLE_MINUTES = 5
    const val TOKEN_REFRESH_MAX_RETRIES = 3

    // Auth
    const val MAX_LOGIN_ATTEMPTS_BEFORE_LOCKOUT = 10
    const val LOGIN_LOCKOUT_DURATION_MINUTES = 60

    /** Where GoTrue sends the browser after an e-mail link. Must be in its redirect allow list. */
    const val AUTH_CALLBACK_SCHEME = "lociate"
    const val AUTH_CALLBACK_HOST = "auth-callback"
    const val AUTH_CALLBACK_URL = "$AUTH_CALLBACK_SCHEME://$AUTH_CALLBACK_HOST"

    // Network
    const val CONNECT_TIMEOUT_SECONDS = 30L
    const val READ_TIMEOUT_SECONDS = 60L
    const val MAX_RETRY_ATTEMPTS = 3

    // Notification channels
    const val CHANNEL_GEOFENCE = "geofence_notifications"
    const val CHANNEL_SYNC = "sync_notifications"
    const val CHANNEL_RECORDING = "recording_notifications"
}
