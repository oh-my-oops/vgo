package dev.vgo.ime.ime

import android.text.InputType
import android.view.inputmethod.EditorInfo

data class EditorPolicy(
    val packageName: String = "",
    val bypassVietnamese: Boolean = false,
    val isPassword: Boolean = false,
    val isNumericField: Boolean = false,
    val isMultiline: Boolean = false,
    /** Web address field (Chrome's address bar): Vietnamese is on, but a word ending at . / : @ is
     *  part of an address and stays as typed ("nas.example.com", not "ná.example.com"). */
    val isUri: Boolean = false,
    val imeAction: Int = EditorInfo.IME_ACTION_NONE,
    val initialSelEnd: Int = -1,
    val autoCapSentences: Boolean = false,
    val autoCapWords: Boolean = false,
    val autoCapAll: Boolean = false,
    /** App asked for no suggestions (TYPE_TEXT_FLAG_NO_SUGGESTIONS) or the field bypasses Vietnamese. */
    val noSuggestions: Boolean = false,
    /** Incognito (IME_FLAG_NO_PERSONALIZED_LEARNING): never learn what is typed here. */
    val noLearning: Boolean = false,
) {
    companion object {
        fun fromEditorInfo(info: EditorInfo?): EditorPolicy {
            if (info == null) return EditorPolicy(bypassVietnamese = true)
            val inputType = info.inputType
            val inputClass = inputType and InputType.TYPE_MASK_CLASS
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            val flags = inputType and InputType.TYPE_MASK_FLAGS

            val isPassword = when (inputClass) {
                InputType.TYPE_CLASS_TEXT -> variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
                InputType.TYPE_CLASS_NUMBER -> variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
                else -> false
            }

            val isNumeric = inputClass == InputType.TYPE_CLASS_NUMBER ||
                inputClass == InputType.TYPE_CLASS_PHONE ||
                inputClass == InputType.TYPE_CLASS_DATETIME

            val isEmail = inputClass == InputType.TYPE_CLASS_TEXT && (
                variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS
                )
            // A URI field still takes Vietnamese, as with Gboard: Chrome's address bar is also its
            // search box. Web addresses stay as typed because the engine keeps non-Vietnamese
            // syllables raw ("github", "vnexpress"); it is only kept out of capitals and learning.
            val isUri = inputClass == InputType.TYPE_CLASS_TEXT && variation == InputType.TYPE_TEXT_VARIATION_URI

            val isNullClass = inputClass == InputType.TYPE_NULL
            val bypass = isPassword || isNumeric || isEmail || isNullClass
            val plainText = !bypass && !isUri

            val isMultiline = inputClass == InputType.TYPE_CLASS_TEXT &&
                (flags and InputType.TYPE_TEXT_FLAG_MULTI_LINE) != 0

            val imeAction = info.imeOptions and EditorInfo.IME_MASK_ACTION

            return EditorPolicy(
                packageName = info.packageName.orEmpty(),
                bypassVietnamese = bypass,
                isPassword = isPassword,
                isNumericField = isNumeric,
                isMultiline = isMultiline,
                isUri = isUri,
                imeAction = imeAction,
                initialSelEnd = info.initialSelEnd,
                autoCapSentences = plainText && (flags and InputType.TYPE_TEXT_FLAG_CAP_SENTENCES) != 0,
                autoCapWords = plainText && (flags and InputType.TYPE_TEXT_FLAG_CAP_WORDS) != 0,
                autoCapAll = plainText && (flags and InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS) != 0,
                noSuggestions = bypass || (flags and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS) != 0,
                noLearning = bypass || isUri || (info.imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING) != 0,
            )
        }
    }
}
