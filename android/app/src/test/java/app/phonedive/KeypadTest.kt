package app.phonedive

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KeypadTest {
    private data class Key(val label: String, val top: Int)

    private fun keys(vararg labels: String) = Keypad.keys(labels.mapIndexed { i, l -> Key(l, 100 + i) }, { it.label }, { it.top })
    private val digits = ('0'..'9').map(Char::toString).toTypedArray()

    @Test fun aScreenWithAllDigitsAndEqualsIsACalculator() {
        assertEquals(14, keys(*digits, "+", "−", "×", "=").size)
        assertTrue("a phone keypad", keys(*digits, "*", "#").isEmpty())
        assertTrue("a digit is missing", keys(*digits.drop(1).toTypedArray(), "=").isEmpty())
    }

    @Test fun vivoLabelsWithHiddenMarksAndWordLabelsWork() {
        assertEquals('+', Keypad.symbol("\u200E+\u200E"))
        assertEquals('*', Keypad.symbol("multiply"))
        assertEquals('-', Keypad.symbol("−"))
        assertEquals('7', Keypad.symbol("٧"))
        assertNull(Keypad.symbol("+/-")); assertNull(Keypad.symbol("00")); assertNull(Keypad.symbol("mc")); assertNull(Keypad.symbol("e"))
    }

    @Test fun theKeyWinsOverTheSameDigitInTheDisplay() {
        val found = Keypad.keys((digits + "=").mapIndexed { i, l -> Key(l, 500 + i) } + Key("8", 50), { it.label }, { it.top })
        assertEquals(508, found.getValue('8').top)
    }

    @Test fun textBecomesKeys() {
        val all = keys(*digits, "+", "-", "×", "÷", "=", ".").keys
        assertEquals("125*8=", Keypad.signs("125 x 8 =", all)!!.joinToString(""))
        assertEquals("1000/4=", Keypad.signs("1,000÷4=", all)!!.joinToString(""))
        assertEquals("12*3", Keypad.signs("١٢×٣", all)!!.joinToString(""))
        assertEquals("1.5+2", Keypad.signs("1.5+2", all)!!.joinToString(""))
        assertNull("no key for letters", Keypad.signs("sin(3)", all))
        assertNull(Keypad.signs("", all))
    }
}
