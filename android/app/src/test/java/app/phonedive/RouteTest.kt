package app.phonedive

import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RouteTest {
    private data class Item(val label: String, val control: Boolean = true, val enabled: Boolean = true, val y: Int = 500, val width: Int = 900)

    private fun find(query: String, vararg items: Item) = Route.match(query, items.toList(), { it.label }, { it.enabled }, { it.control })
    private fun hit(query: String, vararg items: Item) = (find(query, *items) as? Route.Match.One)?.item?.label

    @Test fun findsRowsByTheirTitle() {
        assertEquals("Dark theme · Off until sunset", hit("dark theme", Item("Display size"), Item("Dark theme · Off until sunset")))
        assertEquals("Display · Dark theme, font size", hit("Display", Item("Display · Dark theme, font size"), Item("Display over other apps")))
        assertEquals("الإعدادات", hit("الاعدادات", Item("الإعدادات"), Item("الاشعارات")))
    }

    @Test fun triesTheOtherNames() {
        assertEquals("Connections", hit("Network & internet|Connections", Item("Connections"), Item("Sounds")))
        assertEquals("Network & internet", hit("Network & internet|Connections", Item("Network & internet"), Item("Connections")))
    }

    @Test fun neverGuessesBetweenEqualTargets() {
        assertTrue(find("Delete", Item("Delete"), Item("Delete")) is Route.Match.Many)
        assertTrue(find("Sami", Item("Sami Ali"), Item("Sami Omar")) is Route.Match.Many)
        // A plain text with the same words does not compete with the button.
        assertEquals("Send", hit("Send", Item("Send", control = false), Item("Send")))
    }

    @Test fun numbersAndWordsMustAgree() {
        assertNull(hit("Order 12", Item("Order 123"), Item("Order 21")))
        assertEquals("Order 12 · Paid", hit("Order 12", Item("Order 123 · Paid"), Item("Order 12 · Paid")))
        assertNull(hit("Save", Item("Save", enabled = false)))
        assertNull(hit("on", Item("Turn on now")))
    }

    @Test fun namesTheClosestLabelWhenNothingFits() {
        val none = find("Dark mode", Item("Dark theme"), Item("Wallpaper")) as Route.Match.None
        assertEquals("Dark theme", none.closest)
        assertNull((find("Camera", Item("Wallpaper")) as Route.Match.None).closest)
    }

    @Test fun onlyNamedTargetsWorkOnAnUnseenScreen() {
        fun portable(line: String) = Route.portable(Grammar.parse(line)!!)
        for (line in listOf("tap \"Display\"", "tap result 2", "catch \"Skip ad\" 20000", "type \"hello\"", "type \"hello\" -> \"Message\"",
            "enter", "back", "scroll down", "read all", "done \"ok\"", "open \"Clock\"")) assertTrue(line, portable(line))
        for (line in listOf("tap #4", "tap 500 300", "type \"hello\" #3", "swipe 1 2 3 4", "scroll down #3", "answer \"yes\"", "look", "point #3 \"x\""))
            assertFalse(line, portable(line))
        assertEquals("Message", Route.query(Grammar.parse("type \"hello\" -> \"Message\"")!!))
        assertNull(Route.query(Grammar.parse("type \"hello\"")!!))
    }

    @Test fun countsRealResultsOnly() {
        val page = listOf(Item("Search YouTube", y = 60), Item("Sponsored · Buy now today", y = 200), Item("Jazz piano for work · 2 h", y = 420),
            Item("More", y = 430, width = 80), Item("Evening jazz piano · 1 h", y = 700), Item("Home and Shorts bar", y = 960))
        val rows = Route.results(page, { it.label }, { it.control }, { it.y }, { it.y }, { it.width })
        assertEquals(listOf("Jazz piano for work · 2 h", "Evening jazz piano · 1 h"), rows.map { it.label })
        assertFalse(Route.sponsored("Add a comment"))
        assertTrue(Route.sponsored("إعلان"))
    }

    @Test fun dismissesOnlyOffers() {
        assertTrue(Route.dismisses("Not now"))
        assertTrue(Route.dismisses("ليس الآن"))
        for (label in listOf("Cancel", "Skip", "OK", "Allow", "Delete")) assertFalse(label, Route.dismisses(label))
    }

    @Test fun parsesTheNewCommands() {
        assertEquals(listOf(3), Grammar.parse("tap result 3")!!.nums)
        assertNull(Grammar.parse("tap result 0"))
        assertNull(Grammar.parse("tap result 3 now"))
        assertEquals("Skip ad", Grammar.parse("catch \"Skip ad\" 20000")!!.text)
        assertEquals(20, Grammar.parse("read all")!!.nums.first())
        assertEquals(5, Grammar.parse("read")!!.nums.first())
        assertEquals("up", Grammar.parse("read 8 up")!!.word)
        assertNull(Grammar.parse("read the message"))
        assertEquals("top", Grammar.parse("scroll top")!!.word)
        assertEquals("next", Grammar.parse("media next")!!.text)
        assertNull(Grammar.parse("media louder"))
        assertEquals("on", Grammar.parse("torch on")!!.text)
        assertNotNull(Grammar.parse("lock"))
        // The names of one target stay together, also when a line holds two commands.
        assertEquals(listOf("tap \"A|B\"", "back"), Grammar.splitCommands("tap \"A|B\" | back"))
    }

    @Test fun aRowAndItsSwitchAreNotTwoTargets() {
        data class Box(val name: String, val top: Int, val bottom: Int, val left: Int, val toggle: Boolean)
        val inside = { a: Box, b: Box -> a.top >= b.top && a.bottom <= b.bottom && a.left >= b.left }
        val row = Box("row", 100, 200, 0, false)
        val switch = Box("switch", 120, 180, 800, true)
        val other = Box("other", 300, 400, 0, false)
        assertEquals(row, Route.rowOrSwitch(listOf(row, switch), { it.toggle }, inside, toggle = false))
        assertEquals(switch, Route.rowOrSwitch(listOf(row, switch), { it.toggle }, inside, toggle = true))
        assertNull(Route.rowOrSwitch(listOf(row, other), { it.toggle }, inside, toggle = false))
        assertNull(Route.rowOrSwitch(listOf(row, switch.copy(toggle = false)), { it.toggle }, inside, toggle = false))
        val cmd = Grammar.parse("switch \"Dark theme|Dark mode\" on")!!
        assertEquals("Dark theme|Dark mode" to "on", cmd.text to cmd.word)
        assertTrue(Route.portable(cmd))
        assertNull(Grammar.parse("switch \"Dark theme\""))
    }

    @Test fun aRowAtTheEdgeIsNotATarget() {
        assertTrue(Route.cutOff(2338, 2388, 300, 2388, 80))
        assertTrue(Route.cutOff(300, 330, 300, 2388, 80))
        assertFalse(Route.cutOff(2100, 2388, 300, 2388, 80))
        assertFalse("a low row in the middle", Route.cutOff(1000, 1050, 300, 2388, 80))
    }

    @Test fun joinsOverlappingPages() {
        val reader = ListReader()
        assertEquals(4, reader.add(listOf("Inbox", "one", "two", "three")))
        assertEquals(1, reader.add(listOf("two", "three", "four")))
        assertEquals(1, reader.add(listOf("Inbox", "three", "four", "five")))
        assertEquals("Inbox\none\ntwo\nthree\nfour\nfive", reader.text())
        assertEquals(0, reader.add(listOf("Inbox", "four", "five")))
        val small = ListReader(maxChars = 10)
        small.add(listOf("12345", "67890", "abcde"))
        assertTrue(small.full)
        assertEquals(2, small.size)
    }

    @Test fun mapFindsTheWayAndKeepsNoPrivateNames() {
        var now = 1000L
        val map = AppMap { now }
        val app = "com.android.settings"
        assertTrue(map.learn(app, "Settings", "Display · Dark theme, font size", "Display"))
        assertTrue(map.learn(app, "Display", "Screen timeout", "Screen timeout"))
        assertTrue(map.learn(app, "Settings", "Battery", "Battery"))
        assertEquals(listOf("Display", "Screen timeout"), map.path(app, "Settings", "screen timeout"))
        assertEquals(emptyList<String>(), map.path(app, "Settings", "Settings"))
        assertNull(map.path(app, "Battery", "Display"))
        assertFalse(map.learn("com.whatsapp", "Chats", "Sami", "Sami"))
        assertFalse(map.learn(app, "Accounts", "user@example.com", "Account"))
        assertFalse(map.learn(app, "Phone", "0791234567", "Call"))
        assertFalse(map.learn(app, "Display", "Display", "Display"))

        val copy = AppMap { now }.apply { load(map.toJson()) }
        assertEquals(map.describe(app), copy.describe(app))
        assertTrue(copy.describe(app).contains("Settings: \"Display\"; \"Battery\""))
        assertTrue(copy.forget(app, "Settings", "Display"))
        assertNull(copy.path(app, "Settings", "Screen timeout"))
        now += 61L * 24 * 3600 * 1000
        assertEquals("", map.describe(app))
        assertNull(map.path(app, "Settings", "Display"))
    }

    @Test fun pageTitleIsTheHeadingOrTheSelectedTab() {
        fun title(vararg items: Item) = AppMap.pageTitle(items.toList(), { it.label }, { it.y }, { !it.control }, { it.width == 1 })
        assertEquals("Display", title(Item("Brightness", control = false, y = 400), Item("Display", control = false, y = 90)))
        assertEquals("Library", title(Item("Brightness", control = false, y = 400), Item("Library", y = 950, width = 1)))
        assertEquals("", title(Item("Play", y = 400)))
    }

    @Test fun quickHandOnlyOpensThings() {
        assertEquals("open", QuickHand.accept("open \"Spotify\"\n")!!.verb)
        assertEquals("yt", QuickHand.accept("```\nyt \"jazz\"\n```")!!.verb)
        for (reply in listOf("ignore", "tap \"Send\"", "type \"hi\"", "call \"123\"", "whatsapp \"Sami\" \"hi\"", "open \"Mail\" -> \"Send\"", "", "I will open Spotify"))
            assertNull(reply, QuickHand.accept(reply))
        assertTrue(QuickHand.wanted("open spotify and play jazz", "chatgpt", 1))
        assertFalse(QuickHand.wanted("open spotify and play jazz", "chatgpt", 2))
        assertFalse(QuickHand.wanted("open spotify and play jazz", "gemini_flash", 1))
        assertFalse(QuickHand.wanted("what is on my calendar?", "chatgpt", 1))
        assertTrue(QuickHand.same(Grammar.parse("open \"Spotify\"")!!, Grammar.parse("open \"spotify\"")!!))
        assertFalse(QuickHand.same(Grammar.parse("open \"Spotify\"")!!, Grammar.parse("open \"Spotify\" -> \"Search\"")!!))
    }

    private fun clock() = System.nanoTime() / 1_000_000

    @Test fun settleWakesOnTheEventAndThenWaitsForQuiet() = runBlocking {
        val settle = SettleTracker(::clock)
        val start = clock()
        launch { delay(60); settle.note(); delay(40); settle.note() }
        settle.afterAction(start, firstMs = 1000, quietMs = 80, maxMs = 1000)
        val took = clock() - start
        assertTrue("took $took ms", took in 160..600)
    }

    @Test fun settleStopsOnASilentOrRestlessScreen() = runBlocking {
        val settle = SettleTracker(::clock)
        settle.note()
        delay(5)
        val start = clock()
        assertFalse(settle.awaitEvent(start, 100))
        assertTrue(clock() - start in 90..400)
        val noise = launch { while (true) { settle.note(); delay(10) } }
        val again = clock()
        assertFalse(settle.awaitQuiet(again, quietMs = 100, maxMs = 200))
        assertTrue(clock() - again in 190..600)
        noise.cancel()
    }
}
