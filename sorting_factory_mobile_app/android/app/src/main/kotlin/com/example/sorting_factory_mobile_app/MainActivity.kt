package com.example.sorting_factory_mobile_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var btSerialPlugin: ClassicBluetoothSppPlugin? = null
    private var tiltSensorPlugin: DeviceTiltSensorPlugin? = null
    private var jpegEncoderPlugin: NativeFastJpegEncoderPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        btSerialPlugin?.dispose()
        btSerialPlugin = ClassicBluetoothSppPlugin(
            activity = this,
            messenger = messenger,
        )

        tiltSensorPlugin?.dispose()
        tiltSensorPlugin = DeviceTiltSensorPlugin(
            context = this,
            messenger = messenger,
        )

        jpegEncoderPlugin?.dispose()
        jpegEncoderPlugin = NativeFastJpegEncoderPlugin(
            messenger = messenger,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (btSerialPlugin?.onRequestPermissionsResult(requestCode, grantResults) == true) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        jpegEncoderPlugin?.dispose()
        jpegEncoderPlugin = null
        tiltSensorPlugin?.dispose()
        tiltSensorPlugin = null
        btSerialPlugin?.dispose()
        btSerialPlugin = null
        super.onDestroy()
    }
}
