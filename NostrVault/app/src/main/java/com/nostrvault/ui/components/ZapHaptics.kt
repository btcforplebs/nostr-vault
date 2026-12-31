package com.nostrvault.ui.components

import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.view.HapticFeedbackConstants
import android.view.View

/**
 * The strike's feel, as plain numbers so they can be tested without a
 * vibrator. Zapathon mode (Logen 2026-12-31: "don't vibrate the phone too
 * much"): one short, light tick as each bolt lands, never a rumble or a
 * repeat, so ten zaps in a row stay ten soft taps. It replaced the iOS #119
 * charge ticks and strike rumble.
 */
object ZapHapticPattern {
    /** How long the tick lasts on a vibrator that can only be on or off. */
    const val TICK_MS = 12L
    /** The tick's strength, 0..1: well under a full buzz. */
    const val TICK_STRENGTH = 0.4f
    /** [TICK_STRENGTH] as a vibrator amplitude, 1..255. */
    val TICK_AMPLITUDE: Int get() = (TICK_STRENGTH * 255).toInt().coerceIn(1, 255)
}

/**
 * Plays the tick on this device, as its vibrator allows:
 *
 * 1. a crisp `PRIMITIVE_TICK` where the device has one;
 * 2. a [ZapHapticPattern.TICK_MS] pulse, at [ZapHapticPattern.TICK_AMPLITUDE]
 *    where the strength can be set;
 * 3. no usable vibrator: `View.performHapticFeedback(CLOCK_TICK)`, which also
 *    needs no permission and follows the system touch-feedback switch.
 *
 * The system "Touch feedback" switch turns all of it off.
 */
internal object ZapHaptics {

    fun tick(view: View) {
        val context = view.context
        if (!touchFeedbackEnabled(context)) return
        val vibrator = vibrator(context)
        val played = vibrator != null && vibrator.hasVibrator() && runCatching {
            vibrator.play(effect(vibrator))
        }.isSuccess
        if (!played) view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
    }

    private fun effect(vibrator: Vibrator): VibrationEffect {
        if (Build.VERSION.SDK_INT >= 30 &&
            vibrator.areAllPrimitivesSupported(VibrationEffect.Composition.PRIMITIVE_TICK)
        ) {
            return VibrationEffect.startComposition()
                .addPrimitive(VibrationEffect.Composition.PRIMITIVE_TICK, ZapHapticPattern.TICK_STRENGTH)
                .compose()
        }
        val amplitude = if (vibrator.hasAmplitudeControl()) ZapHapticPattern.TICK_AMPLITUDE else VibrationEffect.DEFAULT_AMPLITUDE
        return VibrationEffect.createOneShot(ZapHapticPattern.TICK_MS, amplitude)
    }

    private fun Vibrator.play(effect: VibrationEffect) {
        if (Build.VERSION.SDK_INT >= 33) {
            // Touch usage: the system scales it by the user's touch-feedback
            // intensity, and mutes it when that is off.
            vibrate(effect, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH))
        } else {
            @Suppress("DEPRECATION")
            vibrate(
                effect,
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
        }
    }

    private fun vibrator(context: Context): Vibrator? =
        if (Build.VERSION.SDK_INT >= 31) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    /** From API 33 the touch usage carries the user's setting; before it, read the switch. */
    private fun touchFeedbackEnabled(context: Context): Boolean =
        Build.VERSION.SDK_INT >= 33 || runCatching {
            @Suppress("DEPRECATION")
            Settings.System.getInt(context.contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) != 0
        }.getOrDefault(true)
}
