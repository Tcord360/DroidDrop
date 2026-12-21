package com.photosync.android.clip

/**
 * Recognizes that something was probably copied, from the text of a tapped button ("Copy",
 * "Link kopiëren") or a message on screen ("Copied to clipboard"). A wrong guess is harmless:
 * the clipboard is checked and turns out not to have changed.
 */
object CopyHints {
    private val words = setOf(
        "copy", "copied", "cut", "clipboard",
        "kopiëren", "kopieer", "kopieren", "kopieën", "gekopieerd", "knippen", "klembord",
        "kopiert", "ausschneiden", "zwischenablage",
        "copier", "copié", "couper", "presse-papiers",
        "copiar", "copiado", "cortar", "portapapeles",
        "copia", "copiato", "taglia", "appunti",
    )
    /** This phone's own words for Copy and Cut, in whatever language it's set to. */
    @Volatile var systemWords: Set<String> = emptySet()

    fun matches(text: CharSequence?): Boolean {
        // Real buttons and messages are short; long text is content that happens to contain the word.
        if (text.isNullOrBlank() || text.length > 80) return false
        val s = text.toString().lowercase()
        if (systemWords.any { it == s.trim() }) return true
        return s.split(Regex("[^\\p{L}-]+")).any { it in words }
    }
}
