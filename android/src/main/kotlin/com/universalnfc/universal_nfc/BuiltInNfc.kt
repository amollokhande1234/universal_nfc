package com.universalnfc.universal_nfc

import android.app.Activity
import android.content.Context
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.NfcA
import android.os.Bundle

/**
 * The phone's own NFC chip, used in "reader mode" (the app reads tags itself,
 * no system dialogs). Needs the app to be in the foreground.
 *
 * It keeps the tag connected so that a removed tag can be noticed: Android has
 * no "tag left" callback.
 */
internal class BuiltInNfc(context: Context) {
    private val adapter: NfcAdapter? = try {
        NfcAdapter.getDefaultAdapter(context)
    } catch (_: Exception) {
        null
    }

    private val lock = Any()
    private var nfcA: NfcA? = null
    private var tag: Tag? = null
    private var wantsReaderMode = false
    private var enabledOn: Activity? = null

    fun present(): Boolean = adapter != null

    fun enabled(): Boolean = adapter?.isEnabled == true

    /** Starts reader mode. Must run on the main thread. */
    fun open(activity: Activity?): Boolean {
        val a = adapter ?: return false
        if (!a.isEnabled || activity == null) return false
        wantsReaderMode = true
        return enable(activity)
    }

    /** Stops reader mode. Must run on the main thread. */
    fun close() {
        wantsReaderMode = false
        disable()
        synchronized(lock) { closeTag() }
    }

    /** The app's activity changed (rotation, background, ...). Main thread. */
    fun attachActivity(activity: Activity?) {
        if (activity == null) {
            disable()
            return
        }
        if (wantsReaderMode && enabledOn !== activity) {
            disable()
            enable(activity)
        }
    }

    private fun enable(activity: Activity): Boolean {
        val a = adapter ?: return false
        return try {
            val extras = Bundle().apply {
                putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 100)
            }
            a.enableReaderMode(
                activity,
                NfcAdapter.ReaderCallback { discovered -> onTag(discovered) },
                NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK,
                extras,
            )
            enabledOn = activity
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun disable() {
        val a = adapter
        val activity = enabledOn
        if (a != null && activity != null) {
            try {
                a.disableReaderMode(activity)
            } catch (_: Exception) {
            }
        }
        enabledOn = null
    }

    /** A tag touched the phone (called on a background thread by Android). */
    private fun onTag(discovered: Tag) {
        synchronized(lock) {
            closeTag()
            val a = NfcA.get(discovered) ?: return
            try {
                a.connect()
                a.timeout = 1000
                nfcA = a
                tag = discovered
            } catch (_: Exception) {
                try {
                    a.close()
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun closeTag() {
        try {
            nfcA?.close()
        } catch (_: Exception) {
        }
        nfcA = null
        tag = null
    }

    /** 0 = a tag is on the phone, 2 = no tag (same meaning as a USB reader's slot status). */
    fun slotStatus(): Int = synchronized(lock) {
        val a = nfcA ?: return 2
        val alive = try {
            a.isConnected
        } catch (_: Exception) {
            false
        }
        if (alive) {
            0
        } else {
            closeTag()
            2
        }
    }

    /** ATQA + SAK as a stand-in for an ATR. Null if no tag is connected. */
    fun powerOn(): ByteArray? = synchronized(lock) {
        val a = nfcA ?: return null
        a.atqa + byteArrayOf(a.sak.toByte())
    }

    fun uid(): ByteArray? = synchronized(lock) { tag?.id }

    /** Sends a raw NFC-A command to the tag. Null when the tag does not answer. */
    fun transceive(data: ByteArray): ByteArray? = synchronized(lock) {
        val a = nfcA ?: return null
        try {
            a.transceive(data)
        } catch (_: Exception) {
            null
        }
    }
}
