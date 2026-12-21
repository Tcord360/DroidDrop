package com.photosync.android.clip

import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * The encryption between phone and Mac. The Mac's half is ClipCrypto.swift in
 * github.com/Tcord360/MacClip, whose README describes the protocol.
 *
 * Pairing is a P-256 key exchange checked by comparing a 6-digit code on both screens.
 * Every connection after that uses AES-256-GCM with fresh keys derived from the paired key.
 */
object ClipCrypto {
    fun randomBytes(count: Int) = ByteArray(count).also { SecureRandom().nextBytes(it) }

    fun sha256(vararg parts: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").run { parts.forEach { update(it) }; digest() }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }

    /** HKDF-SHA256 for one 32-byte key. */
    fun hkdf(key: ByteArray, salt: ByteArray, info: String): ByteArray =
        hmac(hmac(salt, key), info.toByteArray() + 1)

    fun newKeyPair(): KeyPair =
        KeyPairGenerator.getInstance("EC").run { initialize(ECGenParameterSpec("secp256r1")); generateKeyPair() }

    /** 04 ‖ x ‖ y, the form both sides exchange. */
    fun encode(key: ECPublicKey): ByteArray =
        byteArrayOf(4) + fixed(key.w.affineX) + fixed(key.w.affineY)

    private fun fixed(n: BigInteger): ByteArray {
        val b = n.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else it }
        return ByteArray(32 - b.size) + b
    }

    private fun decode(bytes: ByteArray): ECPublicKey {
        require(bytes.size == 65 && bytes[0] == 4.toByte()) { "Bad key" }
        val params = AlgorithmParameters.getInstance("EC").run {
            init(ECGenParameterSpec("secp256r1")); getParameterSpec(ECParameterSpec::class.java)
        }
        val point = ECPoint(BigInteger(1, bytes.copyOfRange(1, 33)), BigInteger(1, bytes.copyOfRange(33, 65)))
        // Refuse points that aren't on the curve: they could leak the private key.
        val p = (params.curve.field as java.security.spec.ECFieldFp).p
        val (x, y) = point.affineX to point.affineY
        require(x < p && y < p && y.modPow(BigInteger.valueOf(2), p) ==
            (x.modPow(BigInteger.valueOf(3), p) + params.curve.a * x + params.curve.b).mod(p)) { "Bad key" }
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, params)) as ECPublicKey
    }

    fun commitment(phoneKey: ByteArray, phoneNonce: ByteArray) =
        sha256("macclip-commit".toByteArray(), phoneKey, phoneNonce)

    /** The code both screens show. If they're equal, nobody sits in between. */
    fun code(phoneKey: ByteArray, macKey: ByteArray, phoneNonce: ByteArray, macNonce: ByteArray): String {
        val h = sha256("macclip-sas".toByteArray(), phoneKey, macKey, phoneNonce, macNonce)
        val n = BigInteger(1, h.copyOf(8)).mod(BigInteger.valueOf(1_000_000)).toInt()
        return n.toString().padStart(6, '0')
    }

    fun pairKey(mine: KeyPair, macKey: ByteArray, phoneKey: ByteArray, phoneNonce: ByteArray, macNonce: ByteArray): ByteArray {
        val shared = KeyAgreement.getInstance("ECDH").run { init(mine.private); doPhase(decode(macKey), true); generateSecret() }
        return hkdf(shared, sha256(phoneKey, macKey, phoneNonce, macNonce), "macclip-pair")
    }
}

/** One connection's encryption, phone's end. Each direction has its own key and counts its messages. */
class ClipChannel(pairKey: ByteArray, phoneNonce: ByteArray, macNonce: ByteArray) {
    private val sendKey = SecretKeySpec(ClipCrypto.hkdf(pairKey, phoneNonce + macNonce, "macclip p2m"), "AES")
    private val receiveKey = SecretKeySpec(ClipCrypto.hkdf(pairKey, phoneNonce + macNonce, "macclip m2p"), "AES")
    private var sent = 0L
    private var received = 0L

    private fun cipher(mode: Int, key: SecretKeySpec, counter: Long) = Cipher.getInstance("AES/GCM/NoPadding").apply {
        init(mode, key, GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(counter).array()))
    }

    fun seal(plain: ByteArray): ByteArray = cipher(Cipher.ENCRYPT_MODE, sendKey, sent).doFinal(plain).also { sent++ }
    fun open(frame: ByteArray): ByteArray = cipher(Cipher.DECRYPT_MODE, receiveKey, received).doFinal(frame).also { received++ }
}
