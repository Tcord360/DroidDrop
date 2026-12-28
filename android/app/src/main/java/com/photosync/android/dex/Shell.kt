package com.photosync.android.dex

import android.annotation.SuppressLint
import android.content.AttributionSource
import android.content.Context
import android.content.ContextWrapper
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.hardware.input.InputManager
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.Process
import android.os.SystemClock
import android.view.InputDevice
import android.view.InputEvent
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.Surface
import com.photosync.android.control.VideoSize

/** What the user "shell" can ask of Android and an app can't. None of it is public, so everything goes by name. */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi", "BlockedPrivateApi", "SoonBlockedPrivateApi", "MissingPermission")
class Shell {
    val context: Context
    private val windows: Any
    private val power: Any
    private val screens: Any

    init {
        // Android's own classes expect to run inside an app, so this looks enough like one.
        val threadClass = Class.forName("android.app.ActivityThread")
        val thread = threadClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        threadClass.getDeclaredField("sCurrentActivityThread").apply { isAccessible = true }.set(null, thread)
        threadClass.getDeclaredField("mSystemThread").apply { isAccessible = true }.setBoolean(thread, true)
        // Samsung's display code asks for this one.
        runCatching {
            val controller = Class.forName("android.app.ConfigurationController")
                .getDeclaredConstructor(Class.forName("android.app.ActivityThreadInternal")).apply { isAccessible = true }.newInstance(thread)
            threadClass.getDeclaredField("mConfigurationController").apply { isAccessible = true }.set(thread, controller)
        }
        context = ShellContext(threadClass.getDeclaredMethod("getSystemContext").invoke(thread) as Context)
        windows = service("window", "android.view.IWindowManager")
        power = service("power", "android.os.IPowerManager")
        screens = Class.forName("android.hardware.display.DisplayManagerGlobal").getMethod("getInstance").invoke(null)!!
    }

    private class ShellContext(base: Context) : ContextWrapper(base) {
        override fun getPackageName() = NAME
        override fun getOpPackageName() = NAME
        override fun getAttributionSource(): AttributionSource = AttributionSource.Builder(Process.SHELL_UID).setPackageName(NAME).build()
        override fun getApplicationContext(): Context = this
        override fun createPackageContext(packageName: String, flags: Int): Context = this
        private companion object { const val NAME = "com.android.shell" }
    }

    private fun service(name: String, type: String): Any {
        val binder = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java).invoke(null, name) as IBinder
        return Class.forName("$type\$Stub").getMethod("asInterface", IBinder::class.java).invoke(null, binder)!!
    }

    fun command(vararg words: String): String {
        val p = ProcessBuilder(*words).redirectErrorStream(true).start()
        p.outputStream.close()
        return p.inputStream.bufferedReader().readText().trim().also { p.waitFor() }
    }

    val isSamsung = Build.MANUFACTURER.equals("samsung", ignoreCase = true)
    /** 80500 for One UI 8.5; 0 on other phones. */
    val oneUI: Int = if (isSamsung) command("getprop", "ro.build.version.oneui").toIntOrNull() ?: 0 else 0

    /** Asks something of another app's content provider, and starts that app if it isn't running. */
    fun call(authority: String, method: String, extras: Bundle): Bundle? {
        val type = Class.forName("android.app.IActivityManager")
        val manager = service("activity", type.name)
        val token = Binder()
        val holder = type.getMethod("getContentProviderExternal", String::class.java, Int::class.java, IBinder::class.java, String::class.java)
            .invoke(manager, authority, 0, token, null) ?: return null
        try {
            val provider = holder.javaClass.getField("provider").get(holder) ?: return null
            return Class.forName("android.content.IContentProvider")
                .getMethod("call", AttributionSource::class.java, String::class.java, String::class.java, String::class.java, Bundle::class.java)
                .invoke(provider, context.attributionSource, authority, method, null, extras) as Bundle?
        } finally {
            runCatching { type.getMethod("removeContentProviderExternal", String::class.java, IBinder::class.java).invoke(manager, authority, token) }
        }
    }

    // ---- Displays ----

    fun displays(): List<Int> = (screens.javaClass.getMethod("getDisplayIds").invoke(screens) as IntArray).toList()

    private fun info(id: Int, field: String): Any? {
        val info = screens.javaClass.getMethod("getDisplayInfo", Int::class.java).invoke(screens, id) ?: return null
        return runCatching { info.javaClass.getField(field).get(info) }.getOrNull()
    }

    /** How Android turned that display's picture (Surface.ROTATION_…). */
    fun rotation(id: Int) = info(id, "rotation") as? Int ?: 0

    fun isOverlay(id: Int) = info(id, "type") == 4 // Display.TYPE_OVERLAY

    /** Android's name for a display that stays the same, for tying a mouse to it. */
    fun uniqueId(id: Int) = info(id, "uniqueId") as? String

    fun newDisplay(name: String, size: VideoSize, dpi: Int, surface: Surface, switchable: Boolean): VirtualDisplay {
        // The hidden ones of DisplayManager.VIRTUAL_DISPLAY_FLAG_…
        val touch = 1 shl 6; val rotates = 1 shl 7; val decorations = 1 shl 9; val trusted = 1 shl 10; val ownGroup = 1 shl 11
        val unlocked = 1 shl 12; val noTouchSounds = 1 shl 13; val ownFocus = 1 shl 14; val deviceGroup = 1 shl 15; val canSwitch = 1 shl 17
        val flags = DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC or DisplayManager.VIRTUAL_DISPLAY_FLAG_PRESENTATION or
            touch or rotates or trusted or ownGroup or unlocked or noTouchSounds or ownFocus or deviceGroup or
            // One or the other: Android ignores the switch when it's asked for a taskbar and own content.
            (if (switchable) canSwitch else decorations or DisplayManager.VIRTUAL_DISPLAY_FLAG_OWN_CONTENT_ONLY)
        val manager = DisplayManager::class.java.getDeclaredConstructor(Context::class.java).apply { isAccessible = true }.newInstance(context)
        return manager.createVirtualDisplay(name, size.width, size.height, dpi, surface, flags) ?: throw IllegalStateException("Android made no display")
    }

    fun mirror(name: String, size: VideoSize, of: Int, surface: Surface): VirtualDisplay =
        DisplayManager::class.java.getMethod("createVirtualDisplay", String::class.java, Int::class.java, Int::class.java, Int::class.java, Surface::class.java)
            .invoke(null, name, size.width, size.height, of, surface) as VirtualDisplay

    /** Whether apps can be in windows there, or null when this Android can't say. */
    fun hasWindows(id: Int): Boolean? = runCatching {
        windows.javaClass.getMethod("isEligibleForDesktopMode", Int::class.java).invoke(windows, id) as Boolean
    }.getOrNull()

    /** The Mac's keyboard types there, so the one on the screen stays away. */
    fun hideKeyboard(id: Int) {
        runCatching { windows.javaClass.getMethod("setDisplayImePolicy", Int::class.java, Int::class.java).invoke(windows, id, 2) }
    }

    // ---- Awake ----

    fun wake() {
        val on = runCatching { power.javaClass.getMethod("isDisplayInteractive", Int::class.java).invoke(power, 0) as Boolean }.getOrDefault(false)
        if (on) return
        val now = SystemClock.uptimeMillis()
        for (action in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) {
            val e = KeyEvent(now, now, action, KeyEvent.KEYCODE_WAKEUP, 0, 0, KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD)
            InputEvent::class.java.getMethod("setDisplayId", Int::class.java).invoke(e, 0)
            InputManager::class.java.getMethod("injectInputEvent", InputEvent::class.java, Int::class.java).invoke(input, e, 0)
        }
    }

    fun stayAwake() {
        runCatching {
            power.javaClass.getMethod("userActivity", Int::class.java, Long::class.java, Int::class.java, Int::class.java)
                .invoke(power, 0, SystemClock.uptimeMillis(), 0, 0)
        }
    }

    fun isLocked(): Boolean = runCatching { windows.javaClass.getMethod("isKeyguardLocked").invoke(windows) as Boolean }.getOrDefault(false)

    // ---- Mouse and keyboard ----

    /** Whether Android can leave a mouse's movements as they are. */
    fun hasFlatMouse() = Build.VERSION.SDK_INT > 36 ||
        runCatching { Build.VERSION::class.java.getField("SDK_INT_FULL").getInt(null) >= 3_600_001 }.getOrDefault(false)

    private val input by lazy { context.getSystemService(Context.INPUT_SERVICE) as InputManager }

    /** What's plugged in at [port] works on that display only. */
    fun tie(port: String, uniqueId: String) {
        InputManager::class.java.getMethod("addUniqueIdAssociationByPort", String::class.java, String::class.java).invoke(input, port, uniqueId)
    }
    fun untie(port: String) {
        InputManager::class.java.getMethod("removeUniqueIdAssociationByPort", String::class.java).invoke(input, port)
    }
}
