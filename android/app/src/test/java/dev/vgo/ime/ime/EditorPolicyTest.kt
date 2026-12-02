package dev.vgo.ime.ime

import android.text.InputType
import android.view.inputmethod.EditorInfo
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EditorPolicyTest {
    private fun policy(inputType: Int, imeOptions: Int = 0): EditorPolicy =
        EditorPolicy.fromEditorInfo(EditorInfo().apply {
            this.inputType = inputType
            this.imeOptions = imeOptions
            packageName = "com.android.chrome"
        })

    @Test
    fun chromeAddressBarTakesVietnameseButNoCapsOrLearning() {
        // Chrome's omnibox: TEXT | URI | NO_SUGGESTIONS, action Go.
        val p = policy(0x280011, 0x12000002)
        assertFalse(p.bypassVietnamese)
        assertFalse(p.autoCapSentences)
        assertTrue(p.noLearning)
    }

    @Test
    fun emailAndPasswordFieldsStillBypassVietnamese() {
        val text = InputType.TYPE_CLASS_TEXT
        assertTrue(policy(text or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS).bypassVietnamese)
        assertTrue(policy(text or InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS).bypassVietnamese)
        assertTrue(policy(text or InputType.TYPE_TEXT_VARIATION_PASSWORD).bypassVietnamese)
        assertFalse(policy(text or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES).bypassVietnamese)
    }
}
