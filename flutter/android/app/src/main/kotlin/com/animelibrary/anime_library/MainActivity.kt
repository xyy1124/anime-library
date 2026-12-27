package com.animelibrary.anime_library

import android.content.Context
import android.media.AudioManager
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val channelName = "anime_library/device_controls"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            channelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBrightness" -> result.success(currentBrightness())
                "setBrightness" -> {
                    val value = (call.argument<Double>("value") ?: 0.5).coerceIn(0.0, 1.0)
                    setWindowBrightness(value.toFloat())
                    result.success(value)
                }
                "resetBrightness" -> {
                    setWindowBrightness(WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE)
                    result.success(null)
                }
                "getVolume" -> result.success(currentVolumePercent())
                "setVolume" -> {
                    val percent = (call.argument<Double>("percent") ?: 100.0).coerceIn(0.0, 100.0)
                    val showUi = call.argument<Boolean>("showUi") ?: true
                    result.success(setMediaVolume(percent, showUi))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun currentBrightness(): Double {
        val override = window.attributes.screenBrightness
        if (override >= 0f) return override.toDouble().coerceIn(0.0, 1.0)
        val system = try {
            Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
                128,
            )
        } catch (_: Exception) {
            128
        }
        return (system / 255.0).coerceIn(0.0, 1.0)
    }

    private fun setWindowBrightness(value: Float) {
        runOnUiThread {
            val attributes = window.attributes
            attributes.screenBrightness = value
            window.attributes = attributes
        }
    }

    private fun audioManager(): AudioManager =
        getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun currentVolumePercent(): Double {
        val manager = audioManager()
        val max = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        if (max <= 0) return 100.0
        return manager.getStreamVolume(AudioManager.STREAM_MUSIC) * 100.0 / max
    }

    private fun setMediaVolume(percent: Double, showUi: Boolean): Double {
        val manager = audioManager()
        val max = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        if (max <= 0) return 100.0
        val index = (percent / 100.0 * max).roundToInt().coerceIn(0, max)
        val flags = if (showUi) AudioManager.FLAG_SHOW_UI else 0
        manager.setStreamVolume(AudioManager.STREAM_MUSIC, index, flags)
        return index * 100.0 / max
    }
}
