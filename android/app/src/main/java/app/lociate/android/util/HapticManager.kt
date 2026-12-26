package app.lociate.android.util

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * What a recording feels like, so that it can be made without looking at the phone (US-340).
 * Marked as touch feedback, which the user can turn off in the system settings.
 */
@Singleton
class HapticManager @Inject constructor(
    @ApplicationContext private val context: Context
) {
    private val vibrator: Vibrator by lazy {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
            manager.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }
    }

    /** Two beats, the second lighter. Short, because the microphone hears it. */
    fun recordingStarted() = play(longArrayOf(0, 50, 40, 20), intArrayOf(0, 180, 0, 90))

    fun recordingStopped() = play(longArrayOf(0, 50), intArrayOf(0, 160))

    fun saved() = play(longArrayOf(0, 25, 90, 40, 40, 100), intArrayOf(0, 90, 0, 140, 0, 200))

    fun archived() = play(longArrayOf(0, 25), intArrayOf(0, 120))

    fun failed() = play(longArrayOf(0, 100, 50, 100), intArrayOf(0, 200, 0, 200))

    private fun play(timings: LongArray, amplitudes: IntArray) {
        if (!vibrator.hasVibrator()) return
        val effect = VibrationEffect.createWaveform(timings, amplitudes, -1)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            vibrator.vibrate(
                effect,
                VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH)
            )
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .build()
            )
        }
    }
}
