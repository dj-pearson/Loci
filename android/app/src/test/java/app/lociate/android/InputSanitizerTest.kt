package app.lociate.android

import app.lociate.android.util.InputSanitizer
import com.google.common.truth.Truth.assertThat
import org.junit.Test

class InputSanitizerTest {

    @Test
    fun `sanitize removes XSS script tags`() {
        val input = "<script>alert('xss')</script>"
        val sanitized = InputSanitizer.sanitize(input)
        assertThat(sanitized).doesNotContain("<script>")
        assertThat(sanitized).doesNotContain("</script>")
    }

    @Test
    fun `sanitize trims whitespace`() {
        val input = "  hello world  "
        val sanitized = InputSanitizer.sanitize(input)
        assertThat(sanitized).isEqualTo("hello world")
    }

    @Test
    fun `sanitize stores what the user typed, without HTML escaping`() {
        assertThat(InputSanitizer.sanitize("Tom & Jerry <friends>")).isEqualTo("Tom & Jerry")
        assertThat(InputSanitizer.sanitize("2 < 3 & \"ok\"")).isEqualTo("2 < 3 & \"ok\"")
    }

    @Test
    fun `sanitizeDisplayName keeps names intact and single line`() {
        assertThat(InputSanitizer.sanitizeDisplayName("O'Brien")).isEqualTo("O'Brien")
        assertThat(InputSanitizer.sanitizeDisplayName("Ana\n  Mar\u00eda")).isEqualTo("Ana Mar\u00eda")
        assertThat(InputSanitizer.sanitizeDisplayName("a\u200Bb\u0007")).isEqualTo("ab")
        assertThat(InputSanitizer.sanitizeDisplayName("x".repeat(80))).hasLength(50)
        // An emoji straddling the limit is dropped whole.
        assertThat(InputSanitizer.sanitizeDisplayName("x".repeat(49) + "\uD83D\uDE00"))
            .isEqualTo("x".repeat(49))
    }

    @Test
    fun `sanitizeEmail lowercases and trims`() {
        val email = "  User@Example.COM  "
        val sanitized = InputSanitizer.sanitizeEmail(email)
        assertThat(sanitized).isEqualTo("user@example.com")
    }

    @Test
    fun `isValidEmail accepts valid emails`() {
        assertThat(InputSanitizer.isValidEmail("user@example.com")).isTrue()
        assertThat(InputSanitizer.isValidEmail("a@b.co")).isTrue()
    }

    @Test
    fun `isValidEmail rejects invalid emails`() {
        assertThat(InputSanitizer.isValidEmail("notanemail")).isFalse()
        assertThat(InputSanitizer.isValidEmail("@example.com")).isFalse()
        assertThat(InputSanitizer.isValidEmail("")).isFalse()
    }

    @Test
    fun `isValidDisplayName accepts valid names`() {
        assertThat(InputSanitizer.isValidDisplayName("John Doe")).isTrue()
        assertThat(InputSanitizer.isValidDisplayName("O'Brien")).isTrue()
        assertThat(InputSanitizer.isValidDisplayName("Mary-Jane")).isTrue()
    }

    @Test
    fun `isValidDisplayName rejects invalid names`() {
        assertThat(InputSanitizer.isValidDisplayName("")).isFalse()
        assertThat(InputSanitizer.isValidDisplayName("a".repeat(51))).isFalse()
    }
}
