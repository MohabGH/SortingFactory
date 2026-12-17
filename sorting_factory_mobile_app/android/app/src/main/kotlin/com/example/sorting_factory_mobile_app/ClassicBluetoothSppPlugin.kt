package com.example.sorting_factory_mobile_app

import android.Manifest
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Native Android Bluetooth Classic (RFCOMM SPP) bridge for communicating with
 * ESP32 `BluetoothSerial.h` firmware (`Esp32-code/main.ino`).
 */
class ClassicBluetoothSppPlugin(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = "com.example.sorting_factory_mobile_app/bt_serial/methods"
        const val EVENT_CHANNEL = "com.example.sorting_factory_mobile_app/bt_serial/events"
        const val REQ_BT_PERMISSIONS = 4201
        const val REQ_ENABLE_BT = 4202
        private val SPP_UUID: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)

    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionCallback: ((Boolean) -> Unit)? = null
    private var receiverRegistered = false
    private var stopScanRunnable: Runnable? = null

    @Volatile
    private var activeSocket: BluetoothSocket? = null

    @Volatile
    private var outputStream: OutputStream? = null

    @Volatile
    private var userClosing = false

    private val bluetoothAdapter: BluetoothAdapter?
        get() {
            val manager = activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
            return manager?.adapter
        }

    private val bluetoothReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    val state = intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.ERROR)
                    emitEvent(mapOf("type" to "adapterState", "state" to mapAdapterState(state)))
                }

                BluetoothDevice.ACTION_FOUND -> {
                    val device: BluetoothDevice? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
                    }
                    val rssi = intent.getShortExtra(BluetoothDevice.EXTRA_RSSI, (-60).toShort()).toInt()
                    if (device != null) {
                        emitDevice(device, rssi = rssi)
                    }
                }

                BluetoothAdapter.ACTION_DISCOVERY_STARTED -> {
                    emitEvent(mapOf("type" to "scanState", "scanning" to true))
                }

                BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                    emitEvent(mapOf("type" to "scanState", "scanning" to false))
                }
            }
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        registerReceiverIfNeeded()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        val adapter = bluetoothAdapter
        if (adapter != null) {
            emitEvent(
                mapOf(
                    "type" to "adapterState",
                    "state" to if (adapter.isEnabled) "on" else "off",
                ),
            )
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAdapterState" -> handleGetAdapterState(result)
            "requestEnable" -> handleRequestEnable(result)
            "startScan" -> {
                val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 8000L)
                handleStartScan(timeoutMs, result)
            }
            "stopScan" -> handleStopScan(result)
            "connect" -> {
                val address = call.argument<String>("address")
                if (address.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "Device MAC address is required.", null)
                } else {
                    handleConnect(address, result)
                }
            }
            "disconnect" -> handleDisconnect(result)
            "write" -> {
                val bytes = call.argument<ByteArray>("bytes")
                if (bytes == null) {
                    result.error("INVALID_ARGS", "Byte payload is required.", null)
                } else {
                    handleWrite(bytes, result)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun handleGetAdapterState(result: MethodChannel.Result) {
        val adapter = bluetoothAdapter
        if (adapter == null) {
            result.success("unsupported")
            return
        }
        if (!hasConnectPermission()) {
            // Adapter exists; permissions will be requested on scan/connect.
            result.success(if (adapter.isEnabled) "on" else "off")
            return
        }
        result.success(if (adapter.isEnabled) "on" else "off")
    }

    private fun handleRequestEnable(result: MethodChannel.Result) {
        val adapter = bluetoothAdapter
        if (adapter == null) {
            result.error("UNSUPPORTED", "Bluetooth is not supported on this device.", null)
            return
        }
        ensurePermissions(needScan = false) { granted ->
            if (!granted) {
                emitEvent(mapOf("type" to "adapterState", "state" to "unauthorized"))
                result.error("PERMISSION_DENIED", "Bluetooth permission denied.", null)
                return@ensurePermissions
            }
            if (!adapter.isEnabled) {
                try {
                    @Suppress("MissingPermission")
                    val enableIntent = Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE)
                    activity.startActivityForResult(enableIntent, REQ_ENABLE_BT)
                } catch (e: SecurityException) {
                    result.error("PERMISSION_DENIED", e.message, null)
                    return@ensurePermissions
                }
            }
            result.success(true)
        }
    }

    private fun handleStartScan(timeoutMs: Long, result: MethodChannel.Result) {
        val adapter = bluetoothAdapter
        if (adapter == null) {
            result.error("UNSUPPORTED", "Bluetooth is not available.", null)
            return
        }
        ensurePermissions(needScan = true) { granted ->
            if (!granted) {
                emitEvent(mapOf("type" to "adapterState", "state" to "unauthorized"))
                result.error(
                    "PERMISSION_DENIED",
                    "Bluetooth scan/connect permissions were denied.",
                    null,
                )
                return@ensurePermissions
            }
            if (!adapter.isEnabled) {
                result.error("ADAPTER_OFF", "Bluetooth is turned off.", null)
                return@ensurePermissions
            }

            try {
                // 1. Immediately report already-paired Bluetooth Classic devices
                //    so paired ESP32 boards appear in 0 ms.
                @Suppress("MissingPermission")
                val bonded = adapter.bondedDevices ?: emptySet()
                for (device in bonded) {
                    emitDevice(device, rssi = -45, bonded = true)
                }

                // 2. Start active Classic inquiry discovery for unpaired boards.
                @Suppress("MissingPermission")
                if (adapter.isDiscovering) {
                    adapter.cancelDiscovery()
                }
                cancelScheduledScanStop()
                @Suppress("MissingPermission")
                val started = adapter.startDiscovery()
                if (started) {
                    emitEvent(mapOf("type" to "scanState", "scanning" to true))
                    val stopTask = Runnable { stopDiscoveryInternal() }
                    stopScanRunnable = stopTask
                    mainHandler.postDelayed(stopTask, timeoutMs)
                } else {
                    emitEvent(mapOf("type" to "scanState", "scanning" to false))
                }
                result.success(true)
            } catch (e: SecurityException) {
                result.error("PERMISSION_DENIED", e.message, null)
            }
        }
    }

    private fun handleStopScan(result: MethodChannel.Result) {
        stopDiscoveryInternal()
        result.success(true)
    }

    private fun stopDiscoveryInternal() {
        cancelScheduledScanStop()
        val adapter = bluetoothAdapter ?: return
        if (!hasScanPermission()) return
        try {
            @Suppress("MissingPermission")
            if (adapter.isDiscovering) {
                adapter.cancelDiscovery()
            }
        } catch (_: SecurityException) {
        }
        emitEvent(mapOf("type" to "scanState", "scanning" to false))
    }

    private fun cancelScheduledScanStop() {
        stopScanRunnable?.let { mainHandler.removeCallbacks(it) }
        stopScanRunnable = null
    }

    private fun handleConnect(address: String, result: MethodChannel.Result) {
        val adapter = bluetoothAdapter
        if (adapter == null || !adapter.isEnabled) {
            result.error("ADAPTER_OFF", "Bluetooth is turned off.", null)
            return
        }
        ensurePermissions(needScan = false) { granted ->
            if (!granted) {
                emitEvent(mapOf("type" to "adapterState", "state" to "unauthorized"))
                result.error("PERMISSION_DENIED", "Bluetooth connect permission denied.", null)
                return@ensurePermissions
            }

            stopDiscoveryInternal()
            val device = try {
                adapter.getRemoteDevice(address)
            } catch (e: IllegalArgumentException) {
                result.error("INVALID_ADDRESS", "Invalid Bluetooth address: $address", null)
                return@ensurePermissions
            }

            ioExecutor.execute {
                closeActiveSocket(isUserInitiated = true)
                userClosing = false
                try {
                    val socket = openRfcommSocket(device)
                    activeSocket = socket
                    outputStream = socket.outputStream
                    startReaderThread(socket, socket.inputStream)

                    val resolvedName = safeDeviceName(device)
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "name" to resolvedName,
                                "id" to address,
                            ),
                        )
                    }
                } catch (e: Exception) {
                    closeActiveSocket(isUserInitiated = true)
                    mainHandler.post {
                        result.error(
                            "CONNECT_FAILED",
                            e.message ?: "Could not open Bluetooth Serial SPP link.",
                            null,
                        )
                    }
                }
            }
        }
    }

    @Suppress("MissingPermission")
    private fun openRfcommSocket(device: BluetoothDevice): BluetoothSocket {
        try {
            val secure = device.createRfcommSocketToServiceRecord(SPP_UUID)
            try {
                secure.connect()
                return secure
            } catch (firstError: IOException) {
                try {
                    secure.close()
                } catch (_: IOException) {
                }
                val insecure = device.createInsecureRfcommSocketToServiceRecord(SPP_UUID)
                try {
                    insecure.connect()
                    return insecure
                } catch (_: IOException) {
                    try {
                        insecure.close()
                    } catch (_: IOException) {
                    }
                    throw firstError
                }
            }
        } catch (e: SecurityException) {
            throw IOException("Bluetooth connect permission denied: ${e.message}", e)
        }
    }

    private fun startReaderThread(socket: BluetoothSocket, input: InputStream) {
        val reader = Thread(
            {
                val buffer = ByteArray(1024)
                try {
                    while (!Thread.currentThread().isInterrupted && activeSocket === socket) {
                        val readCount = input.read(buffer)
                        if (readCount < 0) break
                        if (readCount > 0) {
                            val copy = buffer.copyOf(readCount)
                            emitEvent(mapOf("type" to "rxBytes", "bytes" to copy))
                        }
                    }
                } catch (e: IOException) {
                    if (!userClosing && activeSocket === socket) {
                        closeActiveSocket(isUserInitiated = false)
                        emitEvent(
                            mapOf(
                                "type" to "disconnected",
                                "reason" to (e.message ?: "Bluetooth Serial link lost"),
                            ),
                        )
                        return@Thread
                    }
                }
                if (!userClosing && activeSocket === socket) {
                    closeActiveSocket(isUserInitiated = false)
                    emitEvent(
                        mapOf(
                            "type" to "disconnected",
                            "reason" to "Remote device closed Bluetooth Serial connection",
                        ),
                    )
                }
            },
            "BtSerialReader",
        )
        reader.isDaemon = true
        reader.start()
    }

    private fun handleWrite(bytes: ByteArray, result: MethodChannel.Result) {
        ioExecutor.execute {
            val out = outputStream
            val socket = activeSocket
            if (out == null || socket == null || !socket.isConnected) {
                mainHandler.post {
                    result.error("NOT_CONNECTED", "Not connected over Bluetooth Serial.", null)
                }
                return@execute
            }
            try {
                out.write(bytes)
                out.flush()
                mainHandler.post { result.success(true) }
            } catch (e: IOException) {
                mainHandler.post {
                    result.error("WRITE_FAILED", e.message ?: "Serial write failed.", null)
                }
            }
        }
    }

    private fun handleDisconnect(result: MethodChannel.Result) {
        ioExecutor.execute {
            closeActiveSocket(isUserInitiated = true)
            mainHandler.post { result.success(true) }
        }
    }

    private fun closeActiveSocket(isUserInitiated: Boolean) {
        if (isUserInitiated) userClosing = true
        outputStream = null
        val socket = activeSocket
        activeSocket = null
        if (socket != null) {
            try {
                socket.close()
            } catch (_: IOException) {
            }
        }
    }

    private fun emitDevice(device: BluetoothDevice, rssi: Int, bonded: Boolean? = null) {
        if (!hasConnectPermission()) return
        @Suppress("MissingPermission")
        val type = device.type
        // Skip BLE-only devices in Classic Serial mode (keep Classic, Dual, and Unknown).
        if (type == BluetoothDevice.DEVICE_TYPE_LE) return

        val name = safeDeviceName(device)
        @Suppress("MissingPermission")
        val isBonded = bonded ?: (device.bondState == BluetoothDevice.BOND_BONDED)
        emitEvent(
            mapOf(
                "type" to "scanDevice",
                "id" to device.address,
                "name" to name,
                "rssi" to rssi,
                "bonded" to isBonded,
            ),
        )
    }

    private fun safeDeviceName(device: BluetoothDevice): String {
        if (!hasConnectPermission()) return ""
        return try {
            @Suppress("MissingPermission")
            device.name ?: ""
        } catch (_: SecurityException) {
            ""
        }
    }

    private fun hasConnectPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.BLUETOOTH_CONNECT,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun hasScanPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.BLUETOOTH_SCAN,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(
                activity,
                Manifest.permission.ACCESS_FINE_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun ensurePermissions(needScan: Boolean, onResult: (Boolean) -> Unit) {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (!hasConnectPermission()) needed.add(Manifest.permission.BLUETOOTH_CONNECT)
            if (needScan && !hasScanPermission()) needed.add(Manifest.permission.BLUETOOTH_SCAN)
        } else if (needScan && !hasScanPermission()) {
            needed.add(Manifest.permission.ACCESS_FINE_LOCATION)
        }

        if (needed.isEmpty()) {
            onResult(true)
            return
        }
        pendingPermissionCallback = onResult
        ActivityCompat.requestPermissions(activity, needed.toTypedArray(), REQ_BT_PERMISSIONS)
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQ_BT_PERMISSIONS) return false
        val callback = pendingPermissionCallback
        pendingPermissionCallback = null
        val allGranted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        callback?.invoke(allGranted)
        return true
    }

    private fun registerReceiverIfNeeded() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
            addAction(BluetoothDevice.ACTION_FOUND)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_STARTED)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(bluetoothReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            activity.registerReceiver(bluetoothReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun mapAdapterState(state: Int): String = when (state) {
        BluetoothAdapter.STATE_ON -> "on"
        BluetoothAdapter.STATE_TURNING_ON -> "turningOn"
        BluetoothAdapter.STATE_TURNING_OFF -> "turningOff"
        BluetoothAdapter.STATE_OFF -> "off"
        else -> "unknown"
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(payload)
        }
    }

    fun dispose() {
        cancelScheduledScanStop()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        if (receiverRegistered) {
            try {
                activity.unregisterReceiver(bluetoothReceiver)
            } catch (_: IllegalArgumentException) {
            }
            receiverRegistered = false
        }
        ioExecutor.execute {
            closeActiveSocket(isUserInitiated = true)
        }
        ioExecutor.shutdown()
    }
}
