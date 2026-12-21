package app.phonedive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ModelPromptsTest {
    @Test
    fun allSixProfilesProduceDistinctAndroidPromptsWithoutIosLeakage() {
        val prompts = ModelPromptProfile.entries.associateWith {
            ModelPrompts.systemPrompt(it, languageMode = "ar", quietAfterActions = true)
        }

        // All 6 prompts must be distinct
        assertEquals(6, prompts.values.toSet().size)

        // Architecture-specific contracts
        assertTrue(prompts[ModelPromptProfile.GEMINI_LIVE]!!.contains("قواعد اللغة"))
        assertTrue(prompts[ModelPromptProfile.GEMINI_LIVE]!!.contains("[Screen #N]"))
        assertTrue(prompts[ModelPromptProfile.GEMINI_LIVE]!!.contains("STALE SCREEN"))
        assertTrue(prompts[ModelPromptProfile.OPENAI_REALTIME]!!.contains("# Role & Objective"))
        assertTrue(prompts[ModelPromptProfile.OPENAI_REALTIME]!!.contains("input_image"))
        assertTrue(prompts[ModelPromptProfile.CHATGPT]!!.contains("# Output Contract"))
        assertTrue(prompts[ModelPromptProfile.DEEPSEEK]!!.contains("NEVER emit `look`"))
        assertTrue(prompts[ModelPromptProfile.GEMINI_FLASH]!!.contains("NEVER wrap in ``` markdown fences"))
        assertTrue(prompts[ModelPromptProfile.CLAUDE]!!.contains("<output_contract>"))
        assertTrue(prompts[ModelPromptProfile.CLAUDE]!!.contains("Reply with the single word: ready"))

        // Zero iOS-only verb leakage in any Android prompt or Live tool description
        val iosOnly = listOf("appstore", "shortcut \"", "spotlight", "App Library", "iPhone")
        for ((profile, prompt) in prompts) {
            for (forbidden in iosOnly) {
                assertFalse("Android prompt $profile leaked iOS token: $forbidden", prompt.contains(forbidden))
            }
        }
        for (forbidden in iosOnly) {
            assertFalse("Android RUN_COMMANDS_DESC leaked iOS token: $forbidden", ModelPrompts.RUN_COMMANDS_DESC.contains(forbidden))
        }
    }

    @Test
    fun languageLocksAndQuietToggleDifferentiateOutputs() {
        for (profile in ModelPromptProfile.entries) {
            val ar = ModelPrompts.systemPrompt(profile, "ar", quietAfterActions = true)
            val en = ModelPrompts.systemPrompt(profile, "en", quietAfterActions = true)
            val auto = ModelPrompts.systemPrompt(profile, "auto", quietAfterActions = true)
            assertNotEquals(ar, en)
            assertNotEquals(en, auto)
            assertNotEquals(ar, auto)
        }
        for (live in listOf(ModelPromptProfile.GEMINI_LIVE, ModelPromptProfile.OPENAI_REALTIME)) {
            val quiet = ModelPrompts.systemPrompt(live, "ar", quietAfterActions = true)
            val talk = ModelPrompts.systemPrompt(live, "ar", quietAfterActions = false)
            assertNotEquals(quiet, talk)
            assertTrue(quiet.contains("ZERO"))
            assertTrue(talk.contains("ONE"))
        }
    }

    @Test
    fun everyExampleCommandInTurnBasedAndroidPromptsParsesCleanly() {
        val turnProfiles = listOf(
            ModelPromptProfile.CHATGPT,
            ModelPromptProfile.DEEPSEEK,
            ModelPromptProfile.GEMINI_FLASH,
            ModelPromptProfile.CLAUDE,
        )
        var checked = 0
        for (profile in turnProfiles) {
            val text = ModelPrompts.systemPrompt(profile, languageMode = "ar")
            var inExamples = false
            for (rawLine in text.lines()) {
                val line = rawLine.trim()
                if (line.startsWith("# Examples") || line.startsWith("EXAMPLES") || line == "<examples>") {
                    inExamples = true
                    continue
                }
                if (line == "</examples>" || line.startsWith("Remember:") || line.startsWith("Output raw")) {
                    inExamples = false
                    continue
                }
                if (!inExamples || line.isEmpty()) continue
                if (line.startsWith("Request:") || line.startsWith("User request:") || line.startsWith("Input:") || line == "Output:") {
                    continue
                }
                assertNotNull("Example line in $profile failed Grammar.parse: $line", Grammar.parse(line))
                checked++
            }
        }
        assertTrue("Expected at least 15 example command lines, got $checked", checked >= 15)
    }
}
