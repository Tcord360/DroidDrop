package com.photosync.android.cable

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket

/**
 * For src/test/link_e2e.py: an emulator has no Mac nearby, so a socket to this port of the phone itself (adb leads it to the
 * computer) stands in for Bluetooth. Without a port, nothing is nearby any more.
 */
class TestRadio : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val port = intent.getIntExtra("port", 0)
        Bluetooth.radio = object : Bluetooth.Radio {
            override fun isOn(context: Context) = true
            override fun find(context: Context) = if (port == 0) emptyList() else listOf {
                val socket = Socket("127.0.0.1", port)
                object : Bluetooth.Carrier {
                    override val input: InputStream = socket.getInputStream()
                    override val output: OutputStream = socket.getOutputStream()
                    override fun close() = socket.close()
                }
            }
        }
    }
}
