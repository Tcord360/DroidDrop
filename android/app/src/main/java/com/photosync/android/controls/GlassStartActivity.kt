package com.photosync.android.controls

import android.app.Activity
import android.os.Bundle
import com.photosync.android.link.LinkService

/** Nothing to see: with an app of ours in front for a moment, Android lets the connection start. */
class GlassStartActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        LinkService.startIfOn(this)
        finish()
    }
}
