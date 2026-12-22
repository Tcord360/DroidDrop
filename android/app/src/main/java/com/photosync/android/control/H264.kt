package com.photosync.android.control

import java.io.ByteArrayOutputStream

/** Changes to a video's settings, which come before its first picture. */
object H264 {
    /**
     * [config] (SPS and PPS with start codes) with a promise that pictures come in the order they're shown.
     * Without it, many decoders keep several pictures to themselves before they show the first.
     * Anything unusual is left as it is.
     */
    fun showAtOnce(config: ByteArray): ByteArray = runCatching {
        val start = (0..config.size - 5).first { i -> isStart(config, i) && config[i + 4].toInt() and 31 == 7 } + 4
        val end = (start until config.size - 3).firstOrNull { isStart(config, it) } ?: config.size
        val sps = withoutReordering(config.copyOfRange(start, end)) ?: return config
        config.copyOfRange(0, start) + sps + config.copyOfRange(end, config.size)
    }.getOrDefault(config)

    private fun isStart(b: ByteArray, i: Int) = b[i] == ZERO && b[i + 1] == ZERO && b[i + 2] == ZERO && b[i + 3] == 1.toByte()

    private const val ZERO: Byte = 0

    private class Bits(escaped: ByteArray) {
        /** Without the 3 that's put after two zeros. */
        private val bytes = ByteArrayOutputStream().apply {
            var zeros = 0
            for (b in escaped) {
                if (zeros >= 2 && b == 3.toByte()) { zeros = 0; continue }
                zeros = if (b == ZERO) zeros + 1 else 0
                write(b.toInt())
            }
        }.toByteArray()
        val read = ArrayList<Boolean>()

        fun bit(): Boolean {
            val i = read.size
            return (bytes[i / 8].toInt() shr (7 - i % 8) and 1 == 1).also { read += it }
        }
        fun skip(n: Int) = repeat(n) { bit() }
        /** A number of any length ("ue" in the standard). */
        fun number(): Int {
            var zeros = 0
            while (!bit()) check(++zeros < 32)
            var v = 1L
            repeat(zeros) { v = v * 2 + if (bit()) 1 else 0 }
            return (v - 1).toInt()
        }
    }

    private fun MutableList<Boolean>.number(v: Int) {
        val n = v + 1
        val length = 32 - Integer.numberOfLeadingZeros(n)
        repeat(length - 1) { add(false) }
        for (i in length - 1 downTo 0) add(n shr i and 1 == 1)
    }

    private fun withoutReordering(sps: ByteArray): ByteArray? {
        val b = Bits(sps)
        b.skip(8)
        val profile = (sps[1].toInt() and 255)
        b.skip(24)
        b.number() // id
        if (profile in listOf(100, 110, 122, 244, 44, 83, 86, 118, 128)) {
            if (b.number() == 3) return null
            b.number(); b.number(); b.bit()
            if (b.bit()) return null // scaling lists
        }
        b.number()
        when (b.number()) {
            0 -> b.number()
            1 -> return null
        }
        val references = b.number()
        b.bit()
        b.number(); b.number()
        if (!b.bit()) b.bit()
        b.bit()
        if (b.bit()) repeat(4) { b.number() }
        val out: MutableList<Boolean>
        if (b.bit()) {
            if (b.bit()) { val before = b.read.size; b.skip(8); if (b.read.subList(before, before + 8).all { it }) b.skip(32) }
            if (b.bit()) b.bit()
            if (b.bit()) { b.skip(4); if (b.bit()) b.skip(24) }
            if (b.bit()) { b.number(); b.number() }
            if (b.bit()) b.skip(65)
            if (b.bit()) return null // timing for broadcasts
            if (b.bit()) return null
            b.bit()
            b.bit()
            out = b.read.subList(0, b.read.size - 1)
        } else {
            out = b.read.subList(0, b.read.size - 1)
            out += true
            repeat(8) { out += false }
        }
        out += true
        out += true
        for (v in listOf(0, 0, 16, 16, 0, references.coerceAtLeast(1))) out.number(v)
        out += true
        while (out.size % 8 != 0) out += false

        val bytes = ByteArrayOutputStream()
        var zeros = 0
        for (i in out.indices step 8) {
            val v = (0..7).fold(0) { sum, k -> sum * 2 + if (out[i + k]) 1 else 0 }
            if (zeros >= 2 && v <= 3) { bytes.write(3); zeros = 0 }
            zeros = if (v == 0) zeros + 1 else 0
            bytes.write(v)
        }
        return bytes.toByteArray()
    }
}
