// A small forgiving XML reader for podcast RSS (Audio plan B4). The browser's DOMParser would do, but tests run in
// Node without one, and a real feed is often slightly broken (a stray `&`, an unclosed tag near the end). This reads
// tags, attributes, text, CDATA and the five XML entities plus numeric ones, and resolves namespace prefixes from
// `xmlns:` declarations. Doctypes, comments and processing instructions are skipped; entities a doctype declares are
// never expanded (an unknown `&name;` reads as nothing), so a feed can't pull in a file or blow up in size.
//
// readXml(text, { start(name, uri, attrs), text(str), end(name) }) -> true when it reached the end of the input.
// `name` is the local name; `uri` is the element's namespace URI, or null; `attrs` maps attribute names (as written,
// prefix included) to values. `end` is called once per `start`, innermost first, even for tags left open at the end of
// the input; for those its third argument is true.

const NAMED = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'" }

/** Turns entity references into text. Unknown names read as nothing. */
export function decodeEntities(s) {
  if (!s.includes("&")) return s
  return s.replace(/&(#x[0-9a-f]+|#[0-9]+|[a-z][a-z0-9]*);/gi, (_, e) => {
    if (e[0] !== "#") return NAMED[e] ?? ""
    const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10)
    try { return n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : "" } catch { return "" }
  })
}

const ATTR = /([^\s=/>]+)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g

function readAttrs(raw) {
  const out = {}
  for (const m of raw.matchAll(ATTR)) out[m[1]] = decodeEntities(m[2] ?? m[3] ?? m[4] ?? "")
  return out
}

/** Skips a doctype, including an internal subset in [ ]. -> index after it */
function skipDoctype(xml, at) {
  let depth = 0
  for (let i = at; i < xml.length; i++) {
    const c = xml[i]
    if (c === "[") depth++
    else if (c === "]") depth--
    else if (c === ">" && depth <= 0) return i + 1
  }
  return xml.length
}

export function readXml(xml, on) {
  const open = [] // { qname, local, uri, ns: Map prefix -> uri }
  const nsFor = prefix => { for (let i = open.length - 1; i >= 0; i--) if (open[i].ns.has(prefix)) return open[i].ns.get(prefix); return null }
  const close = (unclosed = false) => { const el = open.pop(); on.end?.(el.local, el.uri, unclosed) }
  let i = 0
  const n = xml.length
  while (i < n) {
    const lt = xml.indexOf("<", i)
    const textEnd = lt < 0 ? n : lt
    if (textEnd > i && open.length) on.text?.(decodeEntities(xml.slice(i, textEnd)))
    if (lt < 0) break
    if (xml.startsWith("<!--", lt)) { const e = xml.indexOf("-->", lt + 4); i = e < 0 ? n : e + 3; continue }
    if (xml.startsWith("<![CDATA[", lt)) {
      const e = xml.indexOf("]]>", lt + 9)
      if (open.length) on.text?.(xml.slice(lt + 9, e < 0 ? n : e))
      i = e < 0 ? n : e + 3
      continue
    }
    if (xml.startsWith("<?", lt)) { const e = xml.indexOf("?>", lt + 2); i = e < 0 ? n : e + 2; continue }
    if (xml.startsWith("<!", lt)) { i = skipDoctype(xml, lt + 2); continue }
    const gt = findTagEnd(xml, lt + 1)
    if (gt < 0) break // cut off mid-tag
    const body = xml.slice(lt + 1, gt)
    i = gt + 1
    if (body[0] === "/") {
      const qname = body.slice(1).trim()
      const at = open.findLastIndex(el => el.qname === qname)
      if (at < 0) continue // a stray end tag: ignore it
      while (open.length > at) close()
      continue
    }
    const selfClosing = body.endsWith("/")
    const inner = selfClosing ? body.slice(0, -1) : body
    const sp = inner.search(/\s/)
    const qname = sp < 0 ? inner : inner.slice(0, sp)
    if (!qname || !/^[A-Za-z_]/.test(qname)) { if (open.length) on.text?.("<"); i = lt + 1; continue }
    const attrs = sp < 0 ? {} : readAttrs(inner.slice(sp))
    const ns = new Map()
    for (const [k, v] of Object.entries(attrs)) {
      if (k === "xmlns") ns.set("", v)
      else if (k.startsWith("xmlns:")) ns.set(k.slice(6), v)
    }
    const colon = qname.indexOf(":")
    const prefix = colon < 0 ? "" : qname.slice(0, colon)
    const local = colon < 0 ? qname : qname.slice(colon + 1)
    const el = { qname, local, uri: null, ns }
    open.push(el)
    el.uri = ns.get(prefix) ?? nsFor(prefix) ?? (prefix ? `prefix:${prefix}` : null)
    on.start?.(local, el.uri, attrs)
    if (selfClosing) close()
  }
  const finished = i >= n && !open.length
  while (open.length) close(true)
  return finished
}

/** The `>` that ends a tag, skipping quoted attribute values. -> index, or -1 when cut off */
function findTagEnd(xml, from) {
  let quote = null
  for (let i = from; i < xml.length; i++) {
    const c = xml[i]
    if (quote) { if (c === quote) quote = null; continue }
    if (c === "\"" || c === "'") quote = c
    else if (c === ">") return i
  }
  return -1
}
