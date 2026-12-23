package com.photosync.android.control

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import kotlin.math.hypot

/**
 * The Mac's picture with its pointer on top. The glass is a trackpad for that pointer. It's drawn here and not
 * in the picture, so it follows the finger at once. The picture fits the view; zoomed in, it follows the pointer.
 *
 * With [extra], it's a display of the phone's own. The Mac's own pointer goes there too, so the Mac draws it, and
 * the glass is a touchscreen: fingers do things where they are.
 */
@SuppressLint("ViewConstructor")
class MacScreenView(context: Context, private val extra: (() -> MacScreen.Extra)? = null, private val onTouch: () -> Unit) :
    FrameLayout(context), TextureView.SurfaceTextureListener, TouchPad.Out, MacScreen.Pointer {
    private val density = resources.displayMetrics.density
    private val picture = TextureView(context)
    private val arrow = Arrow(context)
    private var surface: Surface? = null
    private var pictureWidth = 0
    private var pictureHeight = 0
    private var zoom = 1f
    private var panX = 0f
    private var panY = 0f
    /** Where the Mac's pointer is, as fractions of its screen. */
    private var atX = 0.5f
    private var atY = 0.5f
    private val pad = TouchPad(this, direct = extra != null)
    /** Where the last finger is. */
    private var fingerX = 0f
    private var fingerY = 0f
    /** How wide the Mac thinks the picture is, in points. */
    var points = 0
    private val held = Runnable { pad.heldLongEnough() }

    init {
        contentDescription = if (extra == null) "Your Mac's screen" else "Your Mac's second display"
        picture.surfaceTextureListener = this
        picture.isOpaque = false
        addView(picture, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        arrow.visibility = INVISIBLE
        addView(arrow, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        pad.speed = context.getSharedPreferences("control", Context.MODE_PRIVATE).getFloat("speed", 1f)
    }

    override fun onAttachedToWindow() { super.onAttachedToWindow(); MacScreen.pointer = this }
    override fun onDetachedFromWindow() {
        if (MacScreen.pointer === this) MacScreen.pointer = null
        super.onDetachedFromWindow()
    }

    /** In the background nobody sees it, and Android takes no more pictures: end it there, and start again afterwards. */
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE) restart() else MacScreen.stop()
    }

    fun restart() { arrow.visibility = INVISIBLE; surface?.let { MacScreen.start(context, it, extra?.invoke()) } }

    fun show(width: Int, height: Int) {
        if (width == pictureWidth && height == pictureHeight) return
        pictureWidth = width; pictureHeight = height
        zoom = 1f; panX = 0f; panY = 0f
        place()
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, w: Int, h: Int) { surface = Surface(texture); restart(); place() }
    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, w: Int, h: Int) = place()
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}
    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        MacScreen.stop()
        surface?.release()
        surface = null
        return true
    }

    // ---- Where the picture is ----

    private val fit get() = if (pictureWidth == 0) 1f else minOf(width / pictureWidth.toFloat(), height / pictureHeight.toFloat())
    private val shownWidth get() = pictureWidth * fit * zoom
    private val shownHeight get() = pictureHeight * fit * zoom
    private val originX get() = (width - shownWidth) / 2 + panX
    private val originY get() = (height - shownHeight) / 2 + panY

    private fun place() {
        if (width == 0 || height == 0 || pictureWidth == 0) return
        // Never further than the picture's edge.
        val x = ((shownWidth - width) / 2).coerceAtLeast(0f)
        val y = ((shownHeight - height) / 2).coerceAtLeast(0f)
        panX = panX.coerceIn(-x, x)
        panY = panY.coerceIn(-y, y)
        picture.setTransform(Matrix().apply { setScale(shownWidth / width, shownHeight / height); postTranslate(originX, originY) })
        picture.invalidate()
        arrow.place(originX + atX * shownWidth, originY + atY * shownHeight, shownWidth)
    }

    /** Moves the picture so the pointer stays well inside the view. */
    private fun follow() {
        val room = 56 * density
        val x = originX + atX * shownWidth
        val y = originY + atY * shownHeight
        panX += x.coerceIn(minOf(room, width / 2f), maxOf(width - room, width / 2f)) - x
        panY += y.coerceIn(minOf(room, height / 2f), maxOf(height - room, height / 2f)) - y
        place()
    }

    // ---- The pointer, from the Mac ----

    override fun at(x: Float, y: Float) {
        arrow.visibility = VISIBLE
        atX = x.coerceIn(0f, 1f); atY = y.coerceIn(0f, 1f)
        place()
    }

    override fun looksLike(shape: MacScreen.Shape) { arrow.shape = shape; place() }

    // ---- The fingers ----

    private val canPoint get() = pictureWidth > 0 && MacControl.answer.value.let { it != MacControl.Answer.NOT_ALLOWED && it != MacControl.Answer.OFF }

    private fun point() { if (canPoint) MacControl.moveTo(atX, atY) }

    override fun move(x: Float, y: Float) {
        if (!canPoint) return
        if (extra != null) { pointAtFinger(); return point() }
        // After zooming in somewhere else, it starts from what's in view.
        atX = atX.coerceIn(((0 - originX) / shownWidth).coerceIn(0f, 1f), ((width - originX) / shownWidth).coerceIn(0f, 1f))
        atY = atY.coerceIn(((0 - originY) / shownHeight).coerceIn(0f, 1f), ((height - originY) / shownHeight).coerceIn(0f, 1f))
        atX = (atX + x * density / shownWidth).coerceIn(0f, 1f)
        atY = (atY + y * density / shownHeight).coerceIn(0f, 1f)
        follow()
        point()
    }

    // The place goes along each time: the Mac's own mouse, or another display, may have the pointer.
    override fun click(button: String) { point(); MacControl.click(button) }
    override fun hold(on: Boolean) { if (on) point(); MacControl.hold(on) }
    override fun scroll(phase: String, x: Float, y: Float) {
        if (phase == "begin") point()
        // On a touchscreen, what's under the finger stays under it.
        val pace = if (extra != null && points > 0 && shownWidth > 0) density * points / shownWidth / MAC_SCROLL else 1f
        MacControl.scroll(phase, x * pace, y * pace)
    }

    private fun pointAtFinger() {
        if (pictureWidth == 0) return
        atX = ((fingerX - originX) / shownWidth).coerceIn(0f, 1f)
        atY = ((fingerY - originY) / shownHeight).coerceIn(0f, 1f)
    }

    override fun swipe(direction: String) = MacControl.swipe(direction)
    override fun felt() { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }

    override fun zoom(factor: Float, x: Float, y: Float, dx: Float, dy: Float) {
        val before = zoom
        zoom = (zoom * factor).coerceIn(1f, 6f)
        val f = zoom / before
        // What's between the fingers stays there.
        panX = (x * density - width / 2f) * (1 - f) + (panX + dx * density) * f
        panY = (y * density - height / 2f) * (1 - f) + (panY + dy * density) * f
        place()
    }

    override fun onInterceptTouchEvent(e: MotionEvent) = true

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        fun fingers(count: Int, without: Int = -1, then: (Float, Float, Float) -> Unit) {
            val left = (0 until e.pointerCount).filter { it != without }.ifEmpty { listOf(0) }
            val x = left.map { e.getX(it) }.average().toFloat()
            val y = left.map { e.getY(it) }.average().toFloat()
            val apart = if (count != 2) 0f else left.map { hypot(e.getX(it) - x, e.getY(it) - y) }.sum()
            then(x / density, y / density, apart / density)
        }
        fingerX = e.x; fingerY = e.y
        if (extra != null && e.actionMasked == MotionEvent.ACTION_DOWN) pointAtFinger()
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (e.actionMasked == MotionEvent.ACTION_DOWN) onTouch()
                fingers(e.pointerCount) { x, y, apart -> pad.fingers(e.pointerCount, x, y, e.eventTime, apart) }
            }
            MotionEvent.ACTION_MOVE -> fingers(e.pointerCount) { x, y, apart -> pad.moved(x, y, e.eventTime, apart) }
            MotionEvent.ACTION_POINTER_UP ->
                fingers(e.pointerCount - 1, e.actionIndex) { x, y, apart -> pad.fingers(e.pointerCount - 1, x, y, e.eventTime, apart) }
            MotionEvent.ACTION_UP -> pad.fingers(0, e.x / density, e.y / density, e.eventTime)
            MotionEvent.ACTION_CANCEL -> pad.cancel()
        }
        if (e.actionMasked == MotionEvent.ACTION_DOWN) postDelayed(held, TouchPad.HOLD) else if (!pad.isWaiting) removeCallbacks(held)
        return true
    }

    /** How far the Mac scrolls for each dp, in MacControl.swift. */
    private companion object { const val MAC_SCROLL = 1.8f }

    /** Draws the pointer: what the Mac says it looks like, or an arrow. */
    private class Arrow(context: Context) : View(context) {
        var shape: MacScreen.Shape? = null
        private val density = resources.displayMetrics.density
        private var x = 0f
        private var y = 0f
        private var screenWidth = 0f
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        private val path = Path().apply {
            moveTo(0f, 0f); lineTo(0f, 17f); lineTo(3.9f, 13.4f); lineTo(6.6f, 19.4f); lineTo(9.2f, 18.2f); lineTo(6.6f, 12.4f); lineTo(12f, 12.4f); close()
        }

        fun place(x: Float, y: Float, screenWidth: Float) { this.x = x; this.y = y; this.screenWidth = screenWidth; invalidate() }

        override fun onDraw(canvas: Canvas) {
            val s = shape
            // As big as on the Mac, but never too small to see.
            if (s != null && s.displayWidth > 0 && s.height > 0) {
                val scale = (screenWidth / s.displayWidth).coerceAtLeast(SMALLEST * density / s.height)
                val left = x - s.tipX * scale
                val top = y - s.tipY * scale
                canvas.drawBitmap(s.image, null, RectF(left, top, left + s.width * scale, top + s.height * scale), paint)
                return
            }
            canvas.translate(x, y)
            canvas.scale(density, density)
            paint.style = Paint.Style.FILL; paint.color = Color.BLACK
            canvas.drawPath(path, paint)
            paint.style = Paint.Style.STROKE; paint.strokeWidth = 1.2f; paint.color = Color.WHITE
            canvas.drawPath(path, paint)
        }

        private companion object { const val SMALLEST = 22f }
    }
}
