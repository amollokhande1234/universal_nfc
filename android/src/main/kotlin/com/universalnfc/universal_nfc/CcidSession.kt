package com.universalnfc.universal_nfc

import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface

/**
 * Talks the USB smart card (CCID) protocol to one slot of one reader.
 *
 * Only the transport lives here. Everything else (polling, reading tags,
 * writing) is done in Dart, shared with the other platforms.
 *
 * CCID message: 10 byte header + data.
 *   byte 0      message type
 *   byte 1..4   data length, little endian
 *   byte 5      slot
 *   byte 6      sequence number
 *   byte 7..9   type specific
 * Reply header is the same, with byte 7 = bStatus and byte 8 = bError.
 */
internal class CcidSession(
    private val connection: UsbDeviceConnection,
    private val itf: UsbInterface,
    private val bulkIn: UsbEndpoint,
    private val bulkOut: UsbEndpoint,
    private val slot: Int = 0,
) {
    private var seq = 0

    private class Reply(
        val seq: Int,
        val status: Int,
        val data: ByteArray,
    ) {
        /** 0 = processed, 1 = failed, 2 = time extension requested. */
        val commandStatus: Int get() = (status shr 6) and 0x03

        /** 0 = card present and active, 1 = present but inactive, 2 = no card. */
        val iccStatus: Int get() = status and 0x03
    }

    /** 0 = card active, 1 = card present (inactive), 2 = no card. Null = no answer. */
    fun slotStatus(): Int? = exchange(PC_TO_RDR_GET_SLOT_STATUS, ByteArray(0))?.iccStatus

    /** Activates the card. Returns the ATR, or null if it could not be activated. */
    fun powerOn(): ByteArray? {
        val reply = exchange(PC_TO_RDR_ICC_POWER_ON, ByteArray(0)) ?: return null
        return if (reply.commandStatus == 0) reply.data else null
    }

    fun powerOff() {
        exchange(PC_TO_RDR_ICC_POWER_OFF, ByteArray(0))
    }

    /** Sends one APDU. Returns the answer including SW1 SW2, or null on failure. */
    fun transmit(apdu: ByteArray): ByteArray? {
        val reply = exchange(PC_TO_RDR_XFR_BLOCK, apdu) ?: return null
        return if (reply.commandStatus == 0) reply.data else null
    }

    fun close() {
        try {
            connection.releaseInterface(itf)
        } catch (_: Exception) {
        }
        connection.close()
    }

    private fun exchange(type: Int, data: ByteArray): Reply? {
        val mySeq = seq
        seq = (seq + 1) and 0xFF

        val message = ByteArray(HEADER + data.size)
        message[0] = type.toByte()
        message[1] = (data.size and 0xFF).toByte()
        message[2] = ((data.size shr 8) and 0xFF).toByte()
        message[3] = ((data.size shr 16) and 0xFF).toByte()
        message[4] = ((data.size shr 24) and 0xFF).toByte()
        message[5] = slot.toByte()
        message[6] = mySeq.toByte()
        // bytes 7..9 stay 0: power select "automatic", bBWI 0, level parameter 0
        data.copyInto(message, HEADER)

        val sent = connection.bulkTransfer(bulkOut, message, message.size, TIMEOUT_MS)
        if (sent != message.size) return null

        repeat(MAX_REPLIES) {
            val reply = readReply() ?: return null
            if (reply.seq != mySeq) return@repeat // an old reply: ignore it
            if (reply.commandStatus == 2) return@repeat // card needs more time: wait
            return reply
        }
        return null
    }

    private fun readReply(): Reply? {
        val buffer = ByteArray(MAX_MESSAGE)
        var got = connection.bulkTransfer(bulkIn, buffer, buffer.size, TIMEOUT_MS)
        if (got < HEADER) return null

        val length = (buffer[1].toInt() and 0xFF) or
            ((buffer[2].toInt() and 0xFF) shl 8) or
            ((buffer[3].toInt() and 0xFF) shl 16) or
            ((buffer[4].toInt() and 0xFF) shl 24)
        if (length < 0 || length > buffer.size - HEADER) return null

        val total = HEADER + length
        while (got < total) {
            val n = connection.bulkTransfer(bulkIn, buffer, got, total - got, TIMEOUT_MS)
            if (n <= 0) return null
            got += n
        }

        return Reply(
            seq = buffer[6].toInt() and 0xFF,
            status = buffer[7].toInt() and 0xFF,
            data = buffer.copyOfRange(HEADER, total),
        )
    }

    private companion object {
        const val HEADER = 10
        const val MAX_MESSAGE = 512
        const val MAX_REPLIES = 10
        const val TIMEOUT_MS = 2000

        const val PC_TO_RDR_ICC_POWER_ON = 0x62
        const val PC_TO_RDR_ICC_POWER_OFF = 0x63
        const val PC_TO_RDR_GET_SLOT_STATUS = 0x65
        const val PC_TO_RDR_XFR_BLOCK = 0x6F
    }
}
