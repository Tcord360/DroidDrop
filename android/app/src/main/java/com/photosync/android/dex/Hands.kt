package com.photosync.android.dex

import android.system.Os
import android.system.OsConstants
import java.io.FileDescriptor
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * A mouse and a keyboard that Android takes for real ones, on one display. DeX draws the pointer, and its windows can be
 * dragged, which doesn't work with taps and swipes made by a program.
 */
class Hands(private val shell: Shell, displayId: Int) : AutoCloseable {
    private val mouse: FileDescriptor
    private val keyboard: FileDescriptor

    init {
        shell.tie(PORT, shell.uniqueId(displayId) ?: throw IllegalStateException("The display has no name"))
        mouse = plugIn("DroidDrop mouse", MOUSE, 1)
        keyboard = plugIn("DroidDrop keyboard", KEYBOARD, 2)
    }

    private fun plugIn(name: String, description: ByteArray, product: Int): FileDescriptor {
        val fd = Os.open("/dev/uhid", OsConstants.O_RDWR, 0)
        val m = Hid.create(name, PORT, description, product)
        Os.write(fd, m, 0, m.size)
        return fd
    }

    private fun report(to: FileDescriptor, data: ByteArray) {
        val m = Hid.input(data)
        Os.write(to, m, 0, m.size)
    }

    /** [buttons]: 1 left, 2 right, 4 middle. The rest is how far it moved and rolled. */
    @Synchronized
    fun mouse(buttons: Int, x: Int, y: Int, wheel: Int, pan: Int) = report(mouse, Hid.mouse(buttons, x, y, wheel, pan))

    /** All keys that are down now, as numbers from the USB standard. */
    @Synchronized
    fun keys(modifiers: Int, keys: List<Int>) = report(keyboard, Hid.keys(modifiers, keys))

    @Synchronized
    override fun close() {
        runCatching { Os.close(mouse) }
        runCatching { Os.close(keyboard) }
        runCatching { shell.untie(PORT) }
    }

    companion object {
        /** What both are plugged into, as far as Android knows. */
        val PORT = "droiddrop:${Os.getpid()}"
        private val MOUSE = Hid.bytes("""
            05 01 09 02 a1 01 09 01 a1 00
            05 09 19 01 29 05 15 00 25 01 95 05 75 01 81 02  95 01 75 03 81 01
            05 01 09 30 09 31 16 01 80 26 ff 7f 75 10 95 02 81 06
            09 38 15 81 25 7f 75 08 95 01 81 06
            05 0c 0a 38 02 15 81 25 7f 75 08 95 01 81 06
            c0 c0""")
        private val KEYBOARD = Hid.bytes("""
            05 01 09 06 a1 01
            05 07 19 e0 29 e7 15 00 25 01 75 01 95 08 81 02
            75 08 95 01 81 01
            05 08 19 01 29 05 75 01 95 05 91 02  75 03 95 01 91 01
            05 07 19 00 29 65 15 00 25 65 75 08 95 06 81 00
            c0""")
    }
}

/** The messages of Linux's /dev/uhid (include/uapi/linux/uhid.h), and what's in them. */
object Hid {
    fun bytes(hex: String) = hex.trim().split(Regex("\\s+")).map { it.toInt(16).toByte() }.toByteArray()

    fun create(name: String, port: String, description: ByteArray, product: Int): ByteArray =
        ByteBuffer.allocate(280 + description.size).order(ByteOrder.nativeOrder()).apply {
            putInt(11) // UHID_CREATE2
            put(name.toByteArray().copyOf(127))
            position(4 + 128)
            put(port.toByteArray().copyOf(63))
            position(4 + 256)
            putShort(description.size.toShort())
            putShort(6) // BUS_VIRTUAL
            putInt(0); putInt(product); putInt(0); putInt(0)
            put(description)
        }.array()

    fun input(data: ByteArray): ByteArray = ByteBuffer.allocate(6 + data.size).order(ByteOrder.nativeOrder())
        .putInt(12) // UHID_INPUT2
        .putShort(data.size.toShort()).put(data).array()

    fun mouse(buttons: Int, x: Int, y: Int, wheel: Int, pan: Int): ByteArray = ByteBuffer.allocate(7).order(ByteOrder.LITTLE_ENDIAN)
        .put((buttons and 31).toByte())
        .putShort(x.coerceIn(-32767, 32767).toShort()).putShort(y.coerceIn(-32767, 32767).toShort())
        .put(wheel.coerceIn(-127, 127).toByte()).put(pan.coerceIn(-127, 127).toByte()).array()

    fun keys(modifiers: Int, keys: List<Int>): ByteArray = ByteArray(8).also { r ->
        r[0] = modifiers.toByte()
        // 1 in every place says "too many keys at once".
        for (i in 0 until 6) r[2 + i] = if (keys.size > 6) 1 else (keys.getOrNull(i) ?: 0).toByte()
    }
}
