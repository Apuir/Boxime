package com.boxime.ime

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.HapticFeedbackConstants
import android.view.View
import org.json.JSONObject

/**
 * Native tactile and audio keypress feedback driven live by BoximeSettingsStore.
 * Supports system haptic mode, 10-step custom vibration strength, ignore-system-haptic
 * override, and keypress click sound volume.
 */
object BoximeFeedbackController {
    @Volatile
    private var vibrationMode = "system" // "system" | "custom" | "off"

    @Volatile
    private var vibrationLevel = 6 // 0..10

    @Volatile
    private var ignoreSystemVibration = true

    @Volatile
    private var soundEnabled = false

    @Volatile
    private var soundVolume = 0.5f

    private var vibrator: Vibrator? = null
    private var audioManager: AudioManager? = null

    private val settingsListener = object : BoximeSettingsStore.Listener {
        override val origin: String = "feedback_native"
        override fun onSettingsChanged(json: String?, revision: Long) {
            applyFromJson(json)
        }
    }

    fun init(context: Context) {
        val appCtx = context.applicationContext
        vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            appCtx.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            appCtx.getSystemService(Vibrator::class.java)
        }
        audioManager = appCtx.getSystemService(AudioManager::class.java)
        applyFromJson(BoximeSettingsStore.currentJson())
        BoximeSettingsStore.addListener(settingsListener)
    }

    fun applyFromJson(json: String?) {
        var nextMode = "system"
        var nextLevel = 6
        var nextIgnore = true
        var nextSound = false
        var nextVol = 0.5f
        if (!json.isNullOrBlank()) {
            try {
                val fb = JSONObject(json).optJSONObject("feedback")
                if (fb != null) {
                    nextMode = fb.optString("vibration_mode", "system")
                    nextLevel = fb.optInt("vibration_level", 6).coerceIn(0, 10)
                    nextIgnore = fb.optBoolean("vibration_ignore_system", true)
                    nextSound = fb.optBoolean("sound_enabled", false)
                    nextVol = fb.optDouble("sound_volume", 0.5).toFloat().coerceIn(0.05f, 1.0f)
                }
            } catch (_: Exception) {
                // Preserve defaults on malformed JSON.
            }
        }
        vibrationMode = nextMode
        vibrationLevel = nextLevel
        ignoreSystemVibration = nextIgnore
        soundEnabled = nextSound
        soundVolume = nextVol
    }

    fun performKeyFeedback(view: View?) {
        performVibration(view)
        if (soundEnabled) {
            try {
                audioManager?.playSoundEffect(AudioManager.FX_KEYPRESS_STANDARD, soundVolume)
            } catch (_: Exception) {
            }
        }
    }

    private fun performVibration(view: View?) {
        when (vibrationMode) {
            "off" -> return
            "custom" -> {
                val level = vibrationLevel
                if (level <= 0) return
                val vib = vibrator ?: return
                if (!vib.hasVibrator()) return
                val durationMs = (7L + level * 3L)
                val amplitude = (25 + level * 23).coerceIn(1, 255)
                val effect = VibrationEffect.createOneShot(durationMs, amplitude)
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val usage = if (ignoreSystemVibration) {
                            VibrationAttributes.USAGE_MEDIA
                        } else {
                            VibrationAttributes.USAGE_TOUCH
                        }
                        val attrs = VibrationAttributes.Builder().setUsage(usage).build()
                        vib.vibrate(effect, attrs)
                    } else {
                        @Suppress("DEPRECATION")
                        val audioAttrs = AudioAttributes.Builder()
                            .setUsage(
                                if (ignoreSystemVibration) AudioAttributes.USAGE_MEDIA
                                else AudioAttributes.USAGE_ASSISTANCE_SONIFICATION
                            )
                            .build()
                        @Suppress("DEPRECATION")
                        vib.vibrate(effect, audioAttrs)
                    }
                } catch (_: Exception) {
                }
            }
            else -> {
                if (view != null) {
                    @Suppress("DEPRECATION")
                    val flags = if (ignoreSystemVibration) {
                        HapticFeedbackConstants.FLAG_IGNORE_GLOBAL_SETTING or
                            HapticFeedbackConstants.FLAG_IGNORE_VIEW_SETTING
                    } else {
                        HapticFeedbackConstants.FLAG_IGNORE_VIEW_SETTING
                    }
                    view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP, flags)
                }
            }
        }
    }

    fun resolveDynamicSeedArgb(context: Context): Int {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return try {
                context.getColor(android.R.color.system_accent1_500)
            } catch (_: Exception) {
                0xFF567BCE.toInt()
            }
        }
        return 0xFF567BCE.toInt()
    }
}
