package app.lociate.android.util

object InputSanitizer {

    /**
     * The same expression as `android.util.Patterns.EMAIL_ADDRESS`, inlined verbatim
     * from AOSP.
     *
     * [isValidEmail] used to call that framework constant directly, which is null on a
     * plain JVM unit test — so both email tests failed with a NullPointerException
     * rather than an assertion. Nothing about validating an email needs the Android
     * framework, and a pure-Kotlin regex is testable without Robolectric.
     */
    private val EMAIL_ADDRESS = Regex(
        "[a-zA-Z0-9+._%\\-+]{1,256}" +
            "@" +
            "[a-zA-Z0-9][a-zA-Z0-9\\-]{0,64}" +
            "(" +
            "\\." +
            "[a-zA-Z0-9][a-zA-Z0-9\\-]{0,25}" +
            ")+"
    )

    const val MAX_DISPLAY_NAME_LENGTH = 50
    private const val MAX_TEXT_LENGTH = 5000

    // A tag starts with a letter, "/" or "!", so "2 < 3" survives.
    private val HTML_TAG = Regex("<[a-zA-Z/!][^>]*>")
    private val CONTROL_CHARACTERS = Regex("[\\p{Cc}&&[^\n\t]]")
    private val ZERO_WIDTH_CHARACTERS =
        Regex("[\\u200B-\\u200D\\uFEFF\\u00AD\\u2060\\u180E]")
    private val HORIZONTAL_WHITESPACE = Regex("[^\\S\\n]+")

    /**
     * Cleans free text for storage: strips tags, control and zero-width characters, and
     * collapses spaces. Same rules as the iOS `InputSanitizer.sanitize`.
     *
     * US-312: this used to HTML-escape instead, so O'Brien was stored as `O&#x27;Brien`
     * and shown that way to the rest of the household. Escaping belongs where HTML is
     * rendered, and neither app renders any.
     */
    fun sanitize(input: String, maxLength: Int = MAX_TEXT_LENGTH): String {
        val cleaned = input
            .replace(HTML_TAG, "")
            .replace(CONTROL_CHARACTERS, "")
            .replace(ZERO_WIDTH_CHARACTERS, "")
            .trim()
            .replace(HORIZONTAL_WHITESPACE, " ")
        if (cleaned.length <= maxLength) return cleaned
        // Never cut a surrogate pair in half.
        val end = if (cleaned[maxLength - 1].isHighSurrogate()) maxLength - 1 else maxLength
        return cleaned.substring(0, end)
    }

    /** Display names are a single line. */
    fun sanitizeDisplayName(name: String): String =
        sanitize(name.replace('\n', ' ').replace('\r', ' '), MAX_DISPLAY_NAME_LENGTH)

    fun sanitizeEmail(email: String): String {
        return email.trim().lowercase()
    }

    fun isValidEmail(email: String): Boolean {
        return EMAIL_ADDRESS.matches(email)
    }

    fun isValidDisplayName(name: String): Boolean {
        return name.isNotBlank() && name.length <= MAX_DISPLAY_NAME_LENGTH
    }
}
