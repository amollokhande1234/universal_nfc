package com.universalnfc.universal_nfc

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.Executors

/**
 * Thin bridge between Dart and Android: external USB smart card readers and the
 * phone's built-in NFC chip. All tag logic stays in Dart.
 *
 * Methods starting with "usb" use an external USB reader, "nfc" the built-in chip.
 */
class UniversalNfcPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private lateinit var nfc: BuiltInNfc
    private var activity: Activity? = null

    // USB transfers block, so they never run on the main thread.
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    private var usbSession: CcidSession? = null

    // ------------------------------------------------------------------ lifecycle

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        nfc = BuiltInNfc(context)
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        main.post { nfc.close() }
        io.execute { closeUsb() }
        io.shutdown()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        nfc.attachActivity(activity)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
        nfc.attachActivity(null)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        nfc.attachActivity(activity)
    }

    override fun onDetachedFromActivity() {
        activity = null
        nfc.attachActivity(null)
    }

    // ------------------------------------------------------------------ calls from Dart

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            // ---- external USB reader
            "usbHost" ->
                result.success(
                    context.packageManager.hasSystemFeature(PackageManager.FEATURE_USB_HOST),
                )

            "usbList" -> result.success(listUsbReaders())

            "usbRequestPermission" ->
                requestUsbPermission(call.argument<String>("deviceName"), result)

            "usbOpen" -> {
                val name = call.argument<String>("deviceName")
                runIo(result) { openUsb(name) }
            }

            "usbClose" -> runIo(result) {
                closeUsb()
                true
            }

            "usbSlotStatus" -> runIo(result) { usbSession?.slotStatus() }

            "usbPowerOn" -> runIo(result) { usbSession?.powerOn() }

            "usbPowerOff" -> runIo(result) {
                usbSession?.powerOff()
                true
            }

            "usbTransmit" -> {
                val apdu = call.argument<ByteArray>("apdu")
                runIo(result) { if (apdu == null) null else usbSession?.transmit(apdu) }
            }

            // ---- built-in NFC chip
            "nfcStatus" ->
                result.success(mapOf("present" to nfc.present(), "enabled" to nfc.enabled()))

            // reader mode is switched on and off from the main thread
            "nfcOpen" -> result.success(nfc.open(activity))

            "nfcClose" -> {
                nfc.close()
                result.success(true)
            }

            "nfcSlotStatus" -> runIo(result) { nfc.slotStatus() }

            "nfcPowerOn" -> runIo(result) { nfc.powerOn() }

            "nfcUid" -> runIo(result) { nfc.uid() }

            "nfcTransceive" -> {
                val data = call.argument<ByteArray>("data")
                runIo(result) { if (data == null) null else nfc.transceive(data) }
            }

            "nfcOpenSettings" -> result.success(openNfcSettings())

            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------------ helpers

    /** Runs [block] off the main thread and answers on the main thread. */
    private fun runIo(result: Result, block: () -> Any?) {
        io.execute {
            val value = try {
                block()
            } catch (e: Exception) {
                main.post { result.error("nfc_error", e.message, null) }
                return@execute
            }
            main.post { result.success(value) }
        }
    }

    private fun openNfcSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_NFC_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            (activity ?: context).startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            try {
                val fallback =
                    Intent(Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                (activity ?: context).startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    // ------------------------------------------------------------------ USB

    private fun usb(): UsbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager

    /** The CCID (USB smart card, class 0x0B) interface of [device], if it has one. */
    private fun findCcidInterface(device: UsbDevice): UsbInterface? {
        for (i in 0 until device.interfaceCount) {
            val itf = device.getInterface(i)
            if (itf.interfaceClass == UsbConstants.USB_CLASS_CSCID) return itf
        }
        return null
    }

    private fun listUsbReaders(): List<Map<String, Any?>> {
        val manager = usb()
        val readers = mutableListOf<Map<String, Any?>>()
        for (device in manager.deviceList.values) {
            if (findCcidInterface(device) == null) continue
            val name = device.productName
                ?: "USB reader %04x:%04x".format(device.vendorId, device.productId)
            readers.add(
                mapOf(
                    "deviceName" to device.deviceName,
                    "vendorId" to device.vendorId,
                    "productId" to device.productId,
                    "productName" to name,
                    "hasPermission" to manager.hasPermission(device),
                ),
            )
        }
        return readers
    }

    /** Shows the system "Allow access to the USB device?" prompt. Answers when the user decides. */
    private fun requestUsbPermission(deviceName: String?, result: Result) {
        val manager = usb()
        val device = manager.deviceList[deviceName]
        if (device == null) {
            result.success(false)
            return
        }
        if (manager.hasPermission(device)) {
            result.success(true)
            return
        }

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, intent: Intent) {
                if (intent.action != PERMISSION_ACTION) return
                try {
                    context.unregisterReceiver(this)
                } catch (_: Exception) {
                }
                result.success(manager.hasPermission(device))
            }
        }
        val filter = IntentFilter(PERMISSION_ACTION)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(receiver, filter)
        }

        // The system fills in the result, so the intent must be mutable (Android 12+).
        val intent = Intent(PERMISSION_ACTION).setPackage(context.packageName)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= 31) flags = flags or PendingIntent.FLAG_MUTABLE
        val pending = PendingIntent.getBroadcast(context, 0, intent, flags)
        manager.requestPermission(device, pending)
    }

    /** Opens the reader and claims its CCID interface. Runs on the io thread. */
    private fun openUsb(deviceName: String?): Boolean {
        closeUsb()
        val manager = usb()
        val device = manager.deviceList[deviceName] ?: return false
        if (!manager.hasPermission(device)) return false
        val itf = findCcidInterface(device) ?: return false

        var bulkIn: UsbEndpoint? = null
        var bulkOut: UsbEndpoint? = null
        for (i in 0 until itf.endpointCount) {
            val endpoint = itf.getEndpoint(i)
            if (endpoint.type != UsbConstants.USB_ENDPOINT_XFER_BULK) continue
            if (endpoint.direction == UsbConstants.USB_DIR_IN) bulkIn = endpoint else bulkOut = endpoint
        }
        if (bulkIn == null || bulkOut == null) return false

        val connection = manager.openDevice(device) ?: return false
        if (!connection.claimInterface(itf, true)) {
            connection.close()
            return false
        }
        usbSession = CcidSession(connection, itf, bulkIn, bulkOut)
        return true
    }

    private fun closeUsb() {
        usbSession?.close()
        usbSession = null
    }

    private companion object {
        const val CHANNEL = "universal_nfc/android"
        const val PERMISSION_ACTION = "com.universalnfc.universal_nfc.USB_PERMISSION"
    }
}
