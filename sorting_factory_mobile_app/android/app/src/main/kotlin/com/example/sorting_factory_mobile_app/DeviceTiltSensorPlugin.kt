package com.example.sorting_factory_mobile_app

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import kotlin.math.abs

/**
 * Streams low-pass-filtered 3-axis gravity / accelerometer vectors `[gx, gy, gz]`
 * (m/s²) to Flutter so Camera Mode can display the exact tilt angle of the phone
 * relative to a horizontal table (`0°` = parallel to table).
 *
 * Filters and throttles sensor callbacks on the native side (max 10 Hz, with a
 * stationary deadband) so high-rate hardware sensor interrupts (50–100 Hz) never
 * flood the Flutter JNI bridge when the phone is resting on its mount.
 */
class DeviceTiltSensorPlugin(
    context: Context,
    messenger: BinaryMessenger,
) : EventChannel.StreamHandler, SensorEventListener {

    companion object {
        const val EVENT_CHANNEL = "com.example.sorting_factory_mobile_app/tilt_sensor/events"
        private const val MIN_EMIT_INTERVAL_MS = 100L
        private const val SMOOTH_ALPHA = 0.28
        private const val DEADBAND_MPS2 = 0.025
    }

    private val sensorManager =
        context.applicationContext.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    private val gravityOrAccelSensor: Sensor? =
        sensorManager?.getDefaultSensor(Sensor.TYPE_GRAVITY)
            ?: sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)

    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private var eventSink: EventChannel.EventSink? = null
    private var registered = false

    private var hasSample = false
    private var smoothX = 0.0
    private var smoothY = 0.0
    private var smoothZ = 0.0

    private var hasEmitted = false
    private var lastEmitElapsedMs = 0L
    private var lastSentX = 0.0
    private var lastSentY = 0.0
    private var lastSentZ = 0.0

    init {
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        resetFilter()
        val manager = sensorManager
        val sensor = gravityOrAccelSensor
        if (manager == null || sensor == null) {
            events?.success(mapOf("available" to false))
            return
        }
        if (!registered) {
            registered = manager.registerListener(
                this,
                sensor,
                SensorManager.SENSOR_DELAY_NORMAL,
            )
            if (!registered) {
                events?.success(mapOf("available" to false))
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        unregisterSensor()
        eventSink = null
    }

    override fun onSensorChanged(event: SensorEvent?) {
        val values = event?.values ?: return
        if (values.size < 3) return
        val sink = eventSink ?: return

        val rx = values[0].toDouble()
        val ry = values[1].toDouble()
        val rz = values[2].toDouble()

        if (!hasSample) {
            smoothX = rx
            smoothY = ry
            smoothZ = rz
            hasSample = true
        } else {
            smoothX += SMOOTH_ALPHA * (rx - smoothX)
            smoothY += SMOOTH_ALPHA * (ry - smoothY)
            smoothZ += SMOOTH_ALPHA * (rz - smoothZ)
        }

        val nowMs = SystemClock.elapsedRealtime()
        if (hasEmitted) {
            if (nowMs - lastEmitElapsedMs < MIN_EMIT_INTERVAL_MS) return
            if (abs(smoothX - lastSentX) < DEADBAND_MPS2 &&
                abs(smoothY - lastSentY) < DEADBAND_MPS2 &&
                abs(smoothZ - lastSentZ) < DEADBAND_MPS2
            ) {
                return
            }
        }

        hasEmitted = true
        lastEmitElapsedMs = nowMs
        lastSentX = smoothX
        lastSentY = smoothY
        lastSentZ = smoothZ

        sink.success(doubleArrayOf(smoothX, smoothY, smoothZ))
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        // No-op.
    }

    private fun resetFilter() {
        hasSample = false
        hasEmitted = false
        lastEmitElapsedMs = 0L
    }

    private fun unregisterSensor() {
        if (registered) {
            sensorManager?.unregisterListener(this)
            registered = false
        }
        resetFilter()
    }

    fun dispose() {
        unregisterSensor()
        eventSink = null
        eventChannel.setStreamHandler(null)
    }
}
