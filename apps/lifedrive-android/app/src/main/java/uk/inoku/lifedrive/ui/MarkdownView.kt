package uk.inoku.lifedrive.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * A small Markdown reader for the guide files and for any .md file in the drive: headings,
 * lists, quotes, code, rules, and inline bold, italic, code and links (bare web addresses
 * too). The iOS app has the same block set in MarkdownViewer.swift; keep them alike.
 */
private sealed interface MdBlock {
    data class Heading(val level: Int, val text: String) : MdBlock
    data class Paragraph(val text: String) : MdBlock
    data class Item(val marker: String, val level: Int, val text: String) : MdBlock
    data class Quote(val text: String) : MdBlock
    data class Code(val text: String) : MdBlock
    data object Rule : MdBlock
}

private val headingLine = Regex("^(#{1,6})\\s+(.*)$")
private val bulletLine = Regex("^[-*+]\\s+(.*)$")
private val numberedLine = Regex("^(\\d+)[.)]\\s+(.*)$")

private fun parseMarkdown(source: String): List<MdBlock> {
    val blocks = mutableListOf<MdBlock>()
    val paragraph = mutableListOf<String>()
    var code: MutableList<String>? = null
    fun flush() {
        if (paragraph.isNotEmpty()) blocks += MdBlock.Paragraph(paragraph.joinToString(" "))
        paragraph.clear()
    }
    for (line in source.replace("\r\n", "\n").split("\n")) {
        val trimmed = line.trim()
        val open = code
        if (open != null) {
            if (trimmed.startsWith("```")) { blocks += MdBlock.Code(open.joinToString("\n")); code = null } else open += line
            continue
        }
        if (trimmed.startsWith("```")) { flush(); code = mutableListOf(); continue }
        if (trimmed.isEmpty()) { flush(); continue }
        val heading = headingLine.find(trimmed)
        if (heading != null) {
            flush(); blocks += MdBlock.Heading(heading.groupValues[1].length, heading.groupValues[2].trim().trim('#').trim()); continue
        }
        if (trimmed.length >= 3 && (trimmed.all { it == '-' } || trimmed.all { it == '*' } || trimmed.all { it == '_' })) {
            flush(); blocks += MdBlock.Rule; continue
        }
        val level = line.takeWhile { it == ' ' }.length / 2
        val bullet = bulletLine.find(trimmed)
        val numbered = numberedLine.find(trimmed)
        val last = blocks.lastOrNull()
        when {
            bullet != null -> { flush(); blocks += MdBlock.Item("•", level, bullet.groupValues[1]) }
            numbered != null -> { flush(); blocks += MdBlock.Item(numbered.groupValues[1] + ".", level, numbered.groupValues[2]) }
            trimmed.startsWith(">") -> {
                flush()
                val quoted = trimmed.removePrefix(">").trim()
                if (last is MdBlock.Quote) blocks[blocks.lastIndex] = MdBlock.Quote(last.text + " " + quoted) else blocks += MdBlock.Quote(quoted)
            }
            // An indented line right after a list item continues that item.
            line.startsWith(" ") && paragraph.isEmpty() && last is MdBlock.Item ->
                blocks[blocks.lastIndex] = last.copy(text = last.text + " " + trimmed)
            else -> paragraph += trimmed
        }
    }
    code?.let { blocks += MdBlock.Code(it.joinToString("\n")) }
    flush()
    return blocks
}

private fun inlineMarkdown(text: String, link: Color, codeBackground: Color): AnnotatedString = buildAnnotatedString {
    var i = 0
    fun closing(token: String, from: Int): Int? = text.indexOf(token, from).takeIf { it > from }
    while (i < text.length) {
        val c = text[i]
        when {
            text.startsWith("**", i) && closing("**", i + 2) != null -> {
                val end = closing("**", i + 2)!!
                withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(inlineMarkdown(text.substring(i + 2, end), link, codeBackground)) }
                i = end + 2
            }
            c == '`' && closing("`", i + 1) != null -> {
                val end = closing("`", i + 1)!!
                withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = codeBackground)) { append(text.substring(i + 1, end)) }
                i = end + 1
            }
            c == '*' && !text.startsWith("**", i) && closing("*", i + 1) != null -> {
                val end = closing("*", i + 1)!!
                withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(inlineMarkdown(text.substring(i + 1, end), link, codeBackground)) }
                i = end + 1
            }
            c == '[' && text.indexOf("](", i) > i && text.indexOf(')', text.indexOf("](", i)) > 0 -> {
                val middle = text.indexOf("](", i)
                val end = text.indexOf(')', middle)
                val url = text.substring(middle + 2, end)
                withLink(LinkAnnotation.Url(url, TextLinkStyles(SpanStyle(color = link, textDecoration = TextDecoration.Underline)))) {
                    append(text.substring(i + 1, middle))
                }
                i = end + 1
            }
            text.startsWith("https://", i) || text.startsWith("http://", i) -> {
                var end = i
                while (end < text.length && !text[end].isWhitespace() && text[end] != ')' && text[end] != '>') end++
                while (end > i && text[end - 1] in ".,;:!?") end--
                val url = text.substring(i, end)
                withLink(LinkAnnotation.Url(url, TextLinkStyles(SpanStyle(color = link, textDecoration = TextDecoration.Underline)))) { append(url) }
                i = end
            }
            else -> { append(c); i++ }
        }
    }
}

@Composable
fun MarkdownText(source: String) {
    val blocks = remember(source) { parseMarkdown(source) }
    val scheme = MaterialTheme.colorScheme
    val link = scheme.primary
    val codeBackground = scheme.surfaceVariant
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        for (block in blocks) when (block) {
            is MdBlock.Heading -> Text(
                inlineMarkdown(block.text, link, codeBackground), fontWeight = FontWeight.Bold,
                style = when (block.level) { 1 -> MaterialTheme.typography.headlineMedium; 2 -> MaterialTheme.typography.titleLarge; else -> MaterialTheme.typography.titleMedium },
                modifier = Modifier.padding(top = if (block.level <= 2) 8.dp else 0.dp),
            )
            is MdBlock.Paragraph -> Text(inlineMarkdown(block.text, link, codeBackground), style = MaterialTheme.typography.bodyLarge)
            is MdBlock.Item -> Row(Modifier.padding(start = (18 * block.level).dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(block.marker, Modifier.width(22.dp), style = MaterialTheme.typography.bodyLarge)
                Text(inlineMarkdown(block.text, link, codeBackground), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
            }
            is MdBlock.Quote -> Row(Modifier.height(IntrinsicSize.Min)) {
                Box(Modifier.width(3.dp).fillMaxHeight().background(scheme.outline))
                Spacer(Modifier.width(12.dp))
                Text(inlineMarkdown(block.text, link, codeBackground), color = scheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
            }
            is MdBlock.Code -> Surface(color = codeBackground, shape = RoundedCornerShape(8.dp)) {
                Text(block.text, Modifier.horizontalScroll(rememberScrollState()).padding(12.dp), fontFamily = FontFamily.Monospace, fontSize = 13.sp)
            }
            MdBlock.Rule -> HorizontalDivider()
        }
    }
}
