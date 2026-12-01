package com.openvibes.notessync.markdown

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class MarkdownFixtureRoundTripTest {

    @Test
    fun roundTripAllContractFixturesByteForByte() {
        val resourceUrl = javaClass.classLoader.getResource("fixtures/markdown")
        requireNotNull(resourceUrl) { "fixtures/markdown test resources not found on classpath" }

        val fixtureDir = File(resourceUrl.toURI())
        val fixtureFiles = fixtureDir.listFiles { file -> file.isFile && file.extension == "md" }
            ?.sortedBy { it.name }
            .orEmpty()

        assertTrue("Expected at least 4 markdown fixtures, found ${fixtureFiles.size}", fixtureFiles.size >= 4)

        for (file in fixtureFiles) {
            val original = file.readText(Charsets.UTF_8)
            val parsed = MarkdownParser.parse(original)
            val serialized = MarkdownSerializer.serialize(parsed)
            assertEquals("Byte-for-byte mismatch for fixture ${file.name}", original, serialized)
        }
    }

    @Test
    fun headingLevelsBeyondThreeStayParagraph() {
        val input = "#### Level four stays paragraph\n"
        val parsed = MarkdownParser.parse(input)
        assertEquals(1, parsed.size)
        assertTrue(parsed[0] is MarkdownBlock.Paragraph)
        assertEquals(input, MarkdownSerializer.serialize(parsed))
    }

    @Test
    fun canonicalSerializationNormalizesNumberingAndTrailingSpaces() {
        val blocks = listOf(
            MarkdownBlock.NumberedItem(depth = 0, text = "First   ", displayNumber = 9),
            MarkdownBlock.NumberedItem(depth = 0, text = "Second", displayNumber = 42),
            MarkdownBlock.NumberedItem(depth = 1, text = "Sub A", displayNumber = 7),
            MarkdownBlock.NumberedItem(depth = 1, text = "Sub B", displayNumber = 8),
            MarkdownBlock.NumberedItem(depth = 0, text = "Third", displayNumber = 99),
        )
        val expected = """
            1. First
            2. Second
               1. Sub A
               2. Sub B
            3. Third
        """.trimIndent() + "\n"

        assertEquals(expected, MarkdownSerializer.serialize(blocks))
    }

    @Test
    fun emptyParagraphsOnlySerializeToEmptyString() {
        val blocks = listOf(MarkdownBlock.Paragraph(text = ""), MarkdownBlock.Paragraph(text = "   "))
        assertEquals("", MarkdownSerializer.serialize(blocks))
    }

    @Test
    fun allCalloutTypesRoundTrip() {
        val input = buildString {
            for (type in CalloutType.entries) {
                append("> [!${type.name}]\n")
                append("> Message for ${type.name}\n\n")
            }
        }.trimEnd('\n') + "\n"

        val parsed = MarkdownParser.parse(input)
        assertEquals(CalloutType.entries.size, parsed.size)
        assertEquals(input, MarkdownSerializer.serialize(parsed))
    }

    @Test
    fun doubleDigitNumberedParentIndentsChildByFourSpaces() {
        val items = (1..10).map { MarkdownBlock.NumberedItem(depth = 0, text = "Item $it") } +
            listOf(MarkdownBlock.BulletItem(depth = 1, text = "Nested under ten"))
        val serialized = MarkdownSerializer.serialize(items)
        val lines = serialized.trimEnd('\n').split("\n")
        assertEquals("10. Item 10", lines[9])
        assertEquals("    - Nested under ten", lines[10])
        assertEquals(serialized, MarkdownSerializer.serialize(MarkdownParser.parse(serialized)))
    }
}
