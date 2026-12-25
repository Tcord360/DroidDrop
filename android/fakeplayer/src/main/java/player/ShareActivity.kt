package player

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/** Opens Android's own share menu for the picture it's started with, like the Share button of a gallery. */
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return
        val send = Intent(Intent.ACTION_SEND).setType(intent.type).putExtra(Intent.EXTRA_STREAM, intent.data)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        startActivity(Intent.createChooser(send, null))
    }
}
