// The inline markdown a note's text honors, as iOS does (NostrContentFormatter: AttributedString markdown,
// inlineOnlyPreservingWhitespace): **bold** / __bold__, *italic* / _italic_, ~~strike~~ and `code`. Links the author
// typed as markdown stay as typed (MarkdownEscape.linkSyntax), and links and nostr: refs are split out before this
// runs, so it only ever sees plain text. An underscore inside a word (snake_case) is not italic.
const OPEN = /(\*\*|__)(?=\S)|~~(?=\S)|`(?=[^`\n])|(?<![\w*_])[*_](?=[^\s*_])/g
// What each mark opens, read from its place. The text is the one group that took part.
const BODY = {
  "**": /\*\*(.+?)(?<=\S)\*\*/y, "__": /__(.+?)(?<=\S)__/y, "~~": /~~(.+?)(?<=\S)~~/y, "`": /`([^`\n]+)`/y,
  "*": /\*(.+?)(?<=[^\s*_])\*(?![\w*_])/y, "_": /_(.+?)(?<=[^\s*_])_(?![\w*_])/y,
}
const TYPE = { "**": "strong", "__": "strong", "~~": "del", "`": "code", "*": "em", "_": "em" }
const LINE_END = /[\n\r\u2028\u2029]/g

/** [{ type: "text" | "strong" | "em" | "del" | "code", text }] */
export function inlineMarks(input) {
  const text = String(input), out = []
  // A mark with nothing closing it before the line ends: no later one of its kind on that line has either.
  const unclosed = {}
  let at = 0, from = 0
  for (;;) {
    OPEN.lastIndex = from
    const o = OPEN.exec(text)
    if (!o) break
    const mark = o[0], i = o.index, body = BODY[mark]
    from = i + 1
    if (i < (unclosed[mark] ?? 0)) continue
    body.lastIndex = i
    const m = body.exec(text)
    if (!m) { LINE_END.lastIndex = i; unclosed[mark] = LINE_END.exec(text)?.index ?? text.length; continue }
    if (i > at) out.push({ type: "text", text: text.slice(at, i) })
    out.push({ type: TYPE[mark], text: m[1] })
    at = from = i + m[0].length
  }
  if (at < text.length) out.push({ type: "text", text: text.slice(at) })
  return out
}
