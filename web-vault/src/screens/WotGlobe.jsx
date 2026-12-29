// The Web of Trust globe, as the iPhone's: you in the middle, your follows' faces on the sphere round you, the
// extended network on the next shell out and everyone further out on a faint outer one, the most linked of them as
// faces too. Drag to spin it (a flick
// carries on), pinch or the wheel to zoom, double-click to come back to the start; tap a face for its trust card.
// Faces fade and shrink rolling toward the rim and round the back, and give up their seat to a nearer face instead of
// piling up. Only what's on screen is drawn, and nothing is drawn while the globe is still. The maths is
// net/wot-globe.js. `layer` is the picker's layer (LAYER_WEIGHTS): the rest of the globe goes out. `path` is the open
// card's bridges: threads run from the middle through each of them to the person whose card is open, and only they
// and that person stay faces. `lit` (a Set, or null for everyone) is who the filter and, on someone else's globe, your
// layer leave lit; the rest stay as dim stars. `whose` names the person in the middle when it isn't you (See their web),
// written under the middle face as "You" is on yours. `outer` (your own globe only) is the far rings round it
// (wot-outer-rings.js), and `hop` the picked Hop layer: the globe eases out to that ring and shrinks in place inside it
// (net/globe-ring-zoom.js), which becomes a full sphere of its own round it (globe-hop-sphere.js) that turns with it.
// `chain` (net/globe-chain.js) is the open card's path when they are on a hop sphere: a line from them through each
// link's layer in to you. `live` (Map pk -> session) is who is live right now: they are faces with a live ring
// (globe-live-faces.js).
import { meshHost } from "../net/mesh-host.js"
import { useEffect, useRef } from "preact/hooks"
import { getProfile, onProfiles } from "../net/profiles.js"
import { faceCache, FACE_PX } from "../net/face-cache.js"
import { fraction } from "../net/wot.js"
import { globeLabel } from "./wot-list.js"
import {
  RADIUS, newCamera, moving, drag, flick, zoomBy, zoomNow, flyTo, facing, direction, home, step, projector, outline,
  faceShown, faceRadius, dotLight, seatFade, faceSize, seats, hit, onScreen, OUTER_ALPHA, LAYER_WEIGHTS, SIZE, STAR, RIM, STAR_DAY, RIM_DAY, globeDay, starAlpha,
} from "../net/wot-globe.js"
import { lightBand, pointProjector, StarBands, GlStars, packStars } from "./wot-globe-stars.js"
import { drawFlatRings } from "./wot-outer-rings.js"
import { HopSpheres } from "./globe-hop-sphere.js"
import { liveFace, drawLiveRing } from "./globe-live-faces.js"
import { drawChain, chainPoints, DRAW_IN } from "./globe-chain-painter.js"
import { levelFor, easeLevel, innerShrink, innerAlpha } from "../net/globe-ring-zoom.js"

/** New pictures a frame may start loading: a fast spin brings faces into seats faster than they need decoding at once;
 *  the rest show their coloured disc a frame or two longer. */
const LOADS_PER_FRAME = 8
const reducedMotion = () => globalThis.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false
/** How bright someone a filter leaves out stays: still there, just back (TrustMap.StarLight.filteredOut). */
const DIMMED = 0.08
/** A face's own colour while it has no picture: the hue of its spot on the globe, as the iPhone tints it. */
const hueOf = pk => Math.round(fraction(pk, 0) * 360)
/** No path traced: one array, so a render without one doesn't count as a new path. */
const NO_PATH = []
/** Pictures already drawn into small round bitmaps, kept across globes (see `images` below). */
const sharedImages = faceCache({ onDrop: e => { if (typeof e === "object") e.width = e.height = 0 } })

export function WotGlobe({ web, nodes, picked, onPick, centre, onCentred, layer = "everyone", lit = null, path = NO_PATH, whose = null, outer = null, hop = null, chain = NO_PATH, live = null }) {
  const box = useRef(null), canvas = useRef(null), glCanvas = useRef(null)
  const glStars = useRef(null) // the stars' GPU layer under the canvas, or null to draw them on it (wot-globe-stars.js)
  const cam = useRef(newCamera())
  const size = useRef({ w: 0, h: 0 })
  const drawn = useRef([])
  const stars = useRef(null) // this globe's StarBands and star records, reused frame to frame (wot-globe-stars.js)
  const fades = useRef(new Map()) // follow pk -> seat fade 0..1
  const fading = useRef(false)
  const frame = useRef(0), last = useRef(0)
  // picture url -> a small round bitmap of it | "loading" | "failed"; at most FACE_MAX kept (net/face-cache.js). Shared
  // by every globe, so coming back to the tab or moving onto someone's web doesn't load every picture again. A dropped
  // bitmap's pixels are released by shrinking its canvas, not left for the collector.
  const images = useRef(sharedImages)
  const pointers = useRef(new Map())
  const loadsLeft = useRef(0) // pictures this frame may still start loading
  const rims = useRef(RIM) // face rim colours for this frame: RIM, or RIM_DAY in Light
  const gesture = useRef(null)
  const ring = useRef({ level: 0, target: 0 }) // the hop zoom, eased toward the picked hop's level
  const dim = useRef(1) // how strongly the inner globe draws this frame (innerAlpha)
  const spheres = useRef(null) // the picked hop's sphere and those nested in it (globe-hop-sphere.js)
  if (!spheres.current) spheres.current = new HopSpheres()
  const chainBorn = useRef(0) // when the chain started drawing in (performance.now ms)
  const byPk = useRef({ nodes: null, map: null }) // pk -> node, for the chain's links on the inner globe
  const pickedRef = useRef(picked)
  pickedRef.current = picked
  // What the frames draw, read when each frame is drawn: a frame loop started on an earlier render (faces still
  // fading in) would otherwise go on drawing that render's people after the web under it has filled in.
  const scene = useRef(null)
  scene.current = { web, nodes, weights: LAYER_WEIGHTS[layer] ?? LAYER_WEIGHTS.everyone, path, lit, label: whose ?? "You", outer, chain, live }

  const draw = dt => {
    const c = canvas.current
    if (!c) return
    const { w, h } = size.current
    const dpr = globalThis.devicePixelRatio || 1
    const g = c.getContext("2d")
    g.setTransform(dpr, 0, 0, dpr, 0, 0)
    g.clearRect(0, 0, w, h)
    const k = cam.current, project = projector(k, w, h), reduce = reducedMotion()
    loadsLeft.current = LOADS_PER_FRAME
    images.current.frame() // pictures drawn from here on are on screen, and never dropped
    const { web, nodes, weights, path, lit, label, outer, live } = scene.current
    // The far rings behind everything; then the globe, shrunk in place and faded while a Hop layer is picked.
    const level = outer ? ring.current.level : 0, shrink = innerShrink(level)
    if (outer) drawFlatRings(g, outer, { cam: k, w, h, level, spheres: true })
    dim.current = innerAlpha(level)
    if (shrink < 0.999) g.setTransform(dpr * shrink, 0, 0, dpr * shrink, dpr * w / 2 * (1 - shrink), dpr * h / 2 * (1 - shrink))
    g.globalAlpha = dim.current
    if (glCanvas.current) glCanvas.current.style.opacity = dim.current === 1 ? "" : String(dim.current)
    // Light: a daytime sky behind (styles/wot.css), so deeper stars and rims, a sunlit halo, softer thread glow.
    const day = globeDay(), STARS = day ? STAR_DAY : STAR
    rims.current = day ? RIM_DAY : RIM
    // The open card's person and their bridges are lit whatever the layer or filter, and while they're traced only they
    // show as faces (GlobeScene traceTarget): everyone else steps back to a star.
    const target = pickedRef.current && pickedRef.current !== web.me ? pickedRef.current : null
    const traced = target && path.length ? new Set([target, ...path]) : null
    const pinned = pk => pk === target || !!traced?.has(pk)
    const shade = pk => (!lit || lit.has(pk) || pinned(pk) ? 1 : DIMMED)

    // Who is a face and who a star, and each one's weight, depend on the people, the layer, the filter, the open card
    // and the colours, not on the camera: worked out again only when one of those changes (a parent render with the
    // same ones, such as profiles arriving mid-drag, keeps them). A layer the picker put out isn't drawn, and can't be
    // tapped. While a path is traced its people are faces whether or not they had a seat as one (GlobeScene
    // traceBridges).
    if (!stars.current) stars.current = { bands: new StarBands(), nodes: null, weight: null, faces: [], stars: [], packed: null }
    const st = stars.current
    if (st.nodes !== nodes || st.weights !== weights || st.path !== path || st.lit !== lit || st.target !== target || st.live !== live || st.colours !== STARS) {
      Object.assign(st, { nodes, weights, path, lit, target, live, colours: STARS, weight: new Float64Array(nodes.length), faces: [], stars: [], packed: null, pickedPk: undefined })
      nodes.forEach((node, i) => {
        const weight = st.weight[i] = node.layer === "me" ? 0 : pinned(node.pk) ? 1 : weights[node.layer] * shade(node.pk)
        if (weight) (traced ? traced.has(node.pk) : (node.face && shade(node.pk) === 1) || liveFace(live, node.pk, { traced, shade: shade(node.pk) })) ? st.faces.push(i) : st.stars.push(i)
      })
    }
    const into = { x: 0, y: 0, depth: 0, scale: 0 }, put = pointProjector(k, w, h), zoomed = Math.min(k.zoom, 1.8)
    const left = -40, top = -40, right = w + 40, bottom = h + 40 // onScreen's 40 pt margin, inline
    const seen = i => put(nodes[i].p, into) && into.x >= left && into.y >= top && into.x <= right && into.y <= bottom
    // Stars: on the GPU when there is one (wot-globe-stars.js GlStars: nothing per star here), else a few brightness
    // bands per kind on this canvas, a handful of fills for a big web.
    const gl = glStars.current
    if (gl) {
      if (st.packed !== gl) { gl.load(packStars(nodes, st.stars, st.weight, STARS)); st.packed = gl }
      gl.draw(k, w, h, dpr, shrink)
    } else {
      const { bands } = st
      bands.reset()
      for (const i of st.stars) {
        if (!seen(i)) continue
        const kind = nodes[i].layer === "follow" ? "ring" : nodes[i].layer
        bands.add(kind, st.weight[i], lightBand(into.depth), into.x, into.y, SIZE[kind] * into.scale * zoomed)
      }
      bands.draw(g, ({ kind, weight, band }) => {
        const star = STARS[kind]
        return `rgb(${star[0]} ${star[1]} ${star[2]} / ${Math.min(1, starAlpha(star, 0.35 + 0.65 * (band + 0.5) / 4) * weight)})`
      })
    }
    const faces = []
    for (const i of st.faces) {
      if (!seen(i)) continue
      const node = nodes[i], weight = st.weight[i], p = { ...into }, always = !traced && !!live?.has(node.pk), lead = node.layer === "follow"
      const kind = node.pk === target ? "traced" : traced ? "bridge" : lead ? "follow" : "outer"
      faces.push({ pk: node.pk, node, kind, x: p.x, y: p.y, depth: p.depth, r: faceSize(kind === "traced" ? "traced" : lead || always ? "follow" : "outer", p, k.zoom),
        lead: lead || !!traced, always, alpha: Math.min(1, (lead || traced || always ? 1 : OUTER_ALPHA) * weight) })
    }

    // Seats: who shows a face this frame, each fading in or out over a quarter second. You hold the middle seat, so a
    // face rolling across you fades rather than covering you.
    const meP = project([0, 0, 0])
    const me = { pk: web.me, node: nodes[0], kind: "me", x: meP.x, y: meP.y, depth: Infinity, r: faceSize("me", meP, k.zoom), lead: true, alpha: 1, shown: 1, me: true }
    const seated = seats([me, ...faces])
    const out = []
    const next = new Map()
    let still = true
    for (const f of faces) {
      const was = fades.current.get(f.pk) ?? 0 // a new face fades in
      const now = seatFade(was, seated.has(f.pk), dt, reduce)
      if (now !== (seated.has(f.pk) ? 1 : 0)) still = false
      next.set(f.pk, now)
      f.shown = faceShown(f.depth) * now
    }
    fades.current = next
    fading.current = !still

    // Back to front, you on top.
    const all = [...faces.sort((a, b) => a.depth - b.depth), me]

    // The glow behind the middle (GlobeScene: the accent at 0.32).
    const glow = g.createRadialGradient(me.x, me.y, 0, me.x, me.y, me.r * 3)
    if (day) { glow.addColorStop(0, "rgb(255 255 255 / .75)"); glow.addColorStop(0.5, "rgb(229 115 10 / .16)"); glow.addColorStop(1, "rgb(229 115 10 / 0)") }
    else { glow.addColorStop(0, "rgb(230 115 38 / .32)"); glow.addColorStop(1, "rgb(230 115 38 / 0)") }
    g.fillStyle = glow; g.beginPath(); g.arc(me.x, me.y, me.r * 3, 0, 2 * Math.PI); g.fill()

    // The open card's trust path, as the iPhone traces it: from the middle to each bridge showing (a faint inner leg),
    // then on to the person (the outer leg), warm amber over an orange glow.
    // A traced path's people are all faces.
    const at = traced ? new Map(faces.map(f => [f.pk, f])) : null
    const to = at?.get(target)
    if (to) {
      const legs = []
      for (const pk of path) { const b = at.get(pk); if (b && b.depth >= -0.2 && (b.shown ?? 1) >= 0.3) legs.push(b) }
      const stroke = (width, colour, inner) => {
        g.beginPath()
        for (const b of legs) { if (inner) { g.moveTo(me.x, me.y); g.lineTo(b.x, b.y) } else { g.moveTo(b.x, b.y); g.lineTo(to.x, to.y) } }
        g.lineWidth = width; g.strokeStyle = colour; g.stroke()
      }
      if (day) {
        stroke(3, "rgb(229 115 10 / .10)", true); stroke(3, "rgb(229 115 10 / .15)", false)
        stroke(0.8, "rgb(207 106 20 / .5)", true); stroke(1.3, "rgb(207 106 20 / .9)", false)
      } else {
        stroke(3, "rgb(230 115 38 / .16)", true); stroke(3, "rgb(230 115 38 / .25)", false)
        stroke(0.8, "rgb(255 168 77 / .45)", true); stroke(1.3, "rgb(255 168 77 / .9)", false)
      }
    }

    for (const f of all) {
      // A face losing its seat or rolling round the back fades into a star where it sits.
      if (!f.me && f.shown < 1) {
        const star = f.kind === "bridge" || f.kind === "traced" ? STARS.hot : f.kind === "follow" ? STARS.ring : STARS.extended
        g.beginPath(); g.arc(f.x, f.y, SIZE.ring * f.r / SIZE.follow, 0, 2 * Math.PI)
        g.fillStyle = `rgb(${star[0]} ${star[1]} ${star[2]} / ${starAlpha(star, dotLight(f.depth)) * (1 - f.shown)})`; g.fill()
      }
      // A picture is loaded only for a face that holds a seat (seats are bounded by the screen); a face fading out
      // still draws its picture if it's cached, so the cache never thrashes on a big web.
      if (f.shown > 0.01) face(g, f.pk, f.x, f.y, f.me ? f.r : faceRadius(f.r, f.shown), f.shown * f.alpha, f.kind, f.me || seated.has(f.pk))
      out.push({ node: f.node, x: f.x, y: f.y, depth: f.depth, r: f.r, shown: f.shown, face: true })
    }
    // What a tap can land on: these faces, and the stars as this frame put them (worked out only on a tap, starsAt), in
    // the globe's own frame: a tap is taken back through `shrink` first.
    drawn.current = { faces: out, cam: k, w, h, shrink }

    // The middle's name under it: "You", or whose web this is (GlobeScene: the core's label, 13pt bold).
    g.font = "700 13px -apple-system, BlinkMacSystemFont, system-ui, sans-serif"; g.textAlign = "center"; g.textBaseline = "top"
    g.lineWidth = 3; g.lineJoin = "round"; g.strokeStyle = day ? "rgb(255 255 255 / .7)" : "rgb(0 0 0 / .65)"; g.strokeText(label, me.x, me.y + me.r + 5)
    g.fillStyle = day ? "#1e2733" : "#fff"; g.fillText(label, me.x, me.y + me.r + 5)

    // A star whose card is open (a face wears its own rim).
    if (st.pickedPk !== pickedRef.current) { st.pickedPk = pickedRef.current; st.pickedStar = st.pickedPk ? st.stars.find(i => nodes[i].pk === st.pickedPk) : undefined }
    const pi = st.pickedStar
    if (pi !== undefined && seen(pi) && into.depth > -0.2) {
      g.beginPath(); g.arc(into.x, into.y, 9, 0, 2 * Math.PI); g.lineWidth = 2; g.strokeStyle = day ? "rgb(217 164 0)" : "rgb(255 214 10)"; g.stroke()
    }
    g.globalAlpha = 1
    g.setTransform(dpr, 0, 0, dpr, 0, 0)
    // A picked hop's sphere over the globe nested in its middle, turned by the same camera.
    dim.current = 1
    if (outer) spheres.current.draw(g, outer, { cam: k, w, h, level, focus: pickedRef.current, live, picture: pk => !!getProfile(pk)?.picture,
      face: (pk, x, y, r, alpha) => face(g, pk, x, y, r, alpha, "follow", true, !live?.has(pk)) })
    const { chain } = scene.current
    if (outer && chain.length && chain[0].key === pickedRef.current) {
      chainFrame.current = drawChainFrame(g, chain, k, w, h, nodes, shrink)
    } else chainFrame.current = 1
  }

  // A face: the profile picture once it has loaded (asked for only when the face holds a seat and is big enough to see), a
  // coloured disc until then, as Avatar draws it. Each picture is drawn once into a small round bitmap and the frames
  // draw that: a full-size photo scaled down every frame is what makes a big web slow.
  // A face: the profile picture once it has loaded (asked for only when the face holds a seat and is big enough to see),
  // until then a disc of its own colour with the first initial. The rim is tinted by kind (RIM) with a soft glow, as
  // GlobeScene draws faces. Each picture is drawn once into a small round bitmap and the frames draw that: a full-size
  // photo scaled down every frame is what makes a big web slow.
  // `pictureOnly`: draw nothing until the picture is in (a hop sphere's faces: no lettered stand-ins). -> drawn
  const face = (g, pk, x, y, r, alpha, kind, load, pictureOnly = false) => {
    const p = getProfile(pk), url = meshHost(p?.picture) ? "" : p?.picture
    const img = url && images.current.get(url)
    if (url && !img && load && r >= 6 && loadsLeft.current > 0) {
      loadsLeft.current--
      images.current.set(url, "loading")
      const im = new Image()
      im.decoding = "async"; im.referrerPolicy = "no-referrer"
      im.onload = () => { images.current.set(url, roundBitmap(im)); request() }
      im.onerror = () => images.current.set(url, "failed")
      im.src = url
    }
    if (pictureOnly && !(img && typeof img === "object")) return false
    g.globalAlpha = alpha * dim.current
    const rim = rims.current, on = scene.current.live?.get(pk)
    const [rr, rg, rb] = kind === "me" ? rim.bridge : rim[kind] ?? rim.follow
    if (!on) {
      g.beginPath(); g.arc(x, y, r + 1.5, 0, 2 * Math.PI)
      g.lineWidth = 4; g.strokeStyle = `rgb(${rr} ${rg} ${rb} / .22)`; g.stroke()
    }
    if (img && typeof img === "object") g.drawImage(img, x - r, y - r, 2 * r, 2 * r)
    else {
      g.beginPath(); g.arc(x, y, r, 0, 2 * Math.PI); g.fillStyle = `hsl(${hueOf(pk)} 29% 48%)`; g.fill()
      const initial = Array.from(p?.name?.trim() ?? "")[0]?.toUpperCase()
      if (initial && r >= 7) {
        g.font = `700 ${Math.round(r)}px -apple-system, BlinkMacSystemFont, system-ui, sans-serif`; g.textAlign = "center"; g.textBaseline = "middle"
        g.fillStyle = "rgb(255 255 255 / .92)"; g.fillText(initial, x, y + 0.5)
      }
    }
    if (on) drawLiveRing(g, on, x, y, r)
    else {
      g.beginPath(); g.arc(x, y, r, 0, 2 * Math.PI)
      g.lineWidth = Math.max(1.2, r * 0.12); g.strokeStyle = `rgb(${rr} ${rg} ${rb})`; g.stroke()
    }
    g.globalAlpha = dim.current
    return true
  }

  // The card's hop-sphere person's path, through each link's spot as drawn this frame, ending at you. -> its progress
  const chainFrame = useRef(1)
  const drawChainFrame = (g, chain, k, w, h, nodes, shrink) => {
    if (byPk.current.nodes !== nodes) byPk.current = { nodes, map: new Map(nodes.map(n => [n.pk, n])) }
    const put = pointProjector(k, w, h), into = { x: 0, y: 0, depth: 0, scale: 0 }, sp = spheres.current
    const onGlobe = pk => {
      const n = byPk.current.map.get(pk)
      if (!n || !put(n.p, into)) return null
      return { x: w / 2 + (into.x - w / 2) * shrink, y: h / 2 + (into.y - h / 2) * shrink, front: Math.min(1, Math.max(0, (into.depth + 1) / 2)) }
    }
    const pts = chainPoints(chain, (pk, hop) => sp.screenPoint(pk, hop), onGlobe)
    if (!pts) return 1
    pts.push({ x: w / 2, y: h / 2, front: 1 })
    const progress = Math.min(1, (performance.now() - chainBorn.current) / 1000 / DRAW_IN)
    drawChain(g, pts, progress)
    return progress
  }

  // One frame at a time, and only while the globe moves or a face is still fading.
  const request = () => { if (!frame.current) frame.current = requestAnimationFrame(tick) }
  const tick = t => {
    frame.current = 0
    const dt = last.current ? Math.min(0.05, (t - last.current) / 1000) : 1 / 60
    if (moving(cam.current)) cam.current = step(cam.current, dt, reducedMotion())
    const rz = ring.current
    rz.level = easeLevel(rz.level, rz.target, dt, reducedMotion())
    draw(dt)
    if (moving(cam.current) || fading.current || rz.level !== rz.target || chainFrame.current < 1) { last.current = t; request() } else last.current = 0
  }

  // Size: the canvas fills its box at the screen's pixel density.
  useEffect(() => {
    const ro = new ResizeObserver(([e]) => {
      const w = Math.round(e.contentRect.width), h = Math.round(e.contentRect.height)
      const dpr = globalThis.devicePixelRatio || 1
      size.current = { w, h }
      canvas.current.width = glCanvas.current.width = w * dpr; canvas.current.height = glCanvas.current.height = h * dpr
      request()
    })
    ro.observe(box.current)
    const off = onProfiles(request) // names and pictures arriving
    const under = glCanvas.current
    glStars.current = GlStars.create(under)
    const lost = () => { glStars.current = null; request() } // the stars go back on the canvas
    under.addEventListener("webglcontextlost", lost)
    return () => {
      ro.disconnect(); off(); cancelAnimationFrame(frame.current); frame.current = 0
      under.removeEventListener("webglcontextlost", lost)
      glStars.current?.release(); glStars.current = null
    }
  }, [])
  useEffect(request, [nodes, picked, layer, path, lit, outer, live])
  useEffect(() => { chainBorn.current = performance.now(); chainFrame.current = 0; request() }, [chain])
  // A Hop layer eases the globe out to its ring, from rest, so its best people face you (GlobeScene.focus).
  useEffect(() => {
    const target = outer ? levelFor(hop) : 0
    if (target > 0 && target !== ring.current.target) cam.current = home(cam.current)
    ring.current.target = target
    request()
  }, [hop, !!outer])
  useEffect(() => {
    if (!centre) return
    // Someone on a hop's sphere turns to their spot there, not to their spot on the inner globe.
    cam.current = centre === web.me ? home(cam.current) : flyTo(cam.current, facing(spheres.current.direction(centre) ?? direction(centre)))
    request()
    onCentred()
  }, [centre])

  // The last frame's faces and every star on screen in it, for a tap.
  const starsAt = () => {
    const d = drawn.current, st = stars.current
    if (!d || !st?.nodes) return d?.faces ?? []
    const put = pointProjector(d.cam, d.w, d.h), into = { x: 0, y: 0, depth: 0, scale: 0 }, all = [...d.faces]
    for (const i of st.stars) if (put(st.nodes[i].p, into) && onScreen(into.x, into.y, d.w, d.h)) all.push({ node: st.nodes[i], x: into.x, y: into.y, depth: into.depth, face: false })
    return all
  }

  // Gestures: one finger or the mouse spins (a flick carries on), two fingers pinch, the wheel zooms, a double-click
  // goes home, a tap opens a card.
  const local = e => { const r = canvas.current.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top] }
  // A point on screen in the globe's own frame: undoes the shrink a picked hop draws it with.
  const globePoint = ([x, y]) => {
    const d = drawn.current, s = d?.shrink ?? 1
    return s < 0.999 ? [d.w / 2 + (x - d.w / 2) / s, d.h / 2 + (y - d.h / 2) / s] : [x, y]
  }
  const pinchDist = () => { const [a, b] = [...pointers.current.values()]; return Math.hypot(a[0] - b[0], a[1] - b[1]) }
  const down = e => {
    canvas.current.setPointerCapture?.(e.pointerId)
    pointers.current.set(e.pointerId, local(e))
    cam.current = { ...cam.current, spin: [0, 0, 0], target: null, dragging: true }
    const [x, y] = local(e)
    gesture.current = { startX: x, startY: y, moved: 0, samples: [[performance.now(), x, y]], pinch: pointers.current.size === 2 ? pinchDist() : null }
    request()
  }
  const move = e => {
    if (!pointers.current.has(e.pointerId) || !gesture.current) return
    const prev = pointers.current.get(e.pointerId), now = local(e)
    pointers.current.set(e.pointerId, now)
    const gs = gesture.current
    if (pointers.current.size >= 2) {
      const d = pinchDist()
      if (gs.pinch > 0) cam.current = zoomNow(cam.current, d / gs.pinch)
      gs.pinch = d; gs.moved = Infinity
    } else {
      cam.current = drag(cam.current, now[0] - prev[0], now[1] - prev[1])
      gs.moved = Math.max(gs.moved, Math.hypot(now[0] - gs.startX, now[1] - gs.startY))
      gs.samples.push([performance.now(), now[0], now[1]])
      if (gs.samples.length > 6) gs.samples.shift()
    }
    request()
  }
  const up = e => {
    pointers.current.delete(e.pointerId)
    const gs = gesture.current
    if (!gs) return
    if (pointers.current.size) { gs.pinch = pointers.current.size === 2 ? pinchDist() : null; return }
    gesture.current = null
    cam.current = { ...cam.current, dragging: false }
    if (gs.moved < 6) {
      const raw = local(e), [x, y] = globePoint(raw), sp = spheres.current
      // A hop's sphere is in front, except over the inner globe nested in its middle: there the globe's faces come first.
      const onGlobe = () => hit(starsAt(), x, y)?.pk ?? null
      onPick(sp.inHole(...raw) ? onGlobe() ?? sp.hit(...raw) : sp.hit(...raw) ?? onGlobe())
      request()
      return
    }
    // Speed over the last ~80 ms of the drag.
    const t = performance.now(), recent = gs.samples.filter(s => t - s[0] < 80)
    if (recent.length >= 2) {
      const [t0, x0, y0] = recent[0], [t1, x1, y1] = recent.at(-1)
      const dt = Math.max(0.008, (t1 - t0) / 1000)
      cam.current = flick(cam.current, (x1 - x0) / dt, (y1 - y0) / dt, reducedMotion())
    }
    request()
  }
  const wheel = e => {
    e.preventDefault()
    // A trackpad pinch arrives as a wheel with ctrlKey and small deltas; a mouse wheel as bigger ones.
    cam.current = zoomBy(cam.current, Math.exp(-e.deltaY * (e.ctrlKey ? 0.01 : 0.0018)), reducedMotion())
    request()
  }
  useEffect(() => {
    const c = canvas.current
    c.addEventListener("wheel", wheel, { passive: false }) // passive listeners can't stop the page scrolling
    return () => c.removeEventListener("wheel", wheel)
  }, [])
  const key = e => {
    const turns = { ArrowLeft: [-40, 0], ArrowRight: [40, 0], ArrowUp: [0, -40], ArrowDown: [0, 40] }
    if (turns[e.key]) cam.current = drag(cam.current, ...turns[e.key])
    else if (e.key === "+" || e.key === "=") cam.current = zoomBy(cam.current, 1.25, reducedMotion())
    else if (e.key === "-") cam.current = zoomBy(cam.current, 0.8, reducedMotion())
    else if (e.key === "0" || e.key === "Home") cam.current = home(cam.current)
    else return
    e.preventDefault(); request()
  }
  const goHome = () => { cam.current = home(cam.current); request() }

  return (
    <div class="wot-globe" ref={box}>
      <canvas ref={glCanvas} aria-hidden="true" style={{ pointerEvents: "none" }} />
      <canvas ref={canvas} tabIndex={0} role="img"
        aria-label={globeLabel(web, whose)}
        onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onDblClick={goHome} onKeyDown={key} />
    </div>
  )
}

/** BITMAP px square, round, cover-cropped (net/face-cache.js FACE_PX). */
const BITMAP = FACE_PX
function roundBitmap(im) {
  const c = document.createElement("canvas")
  c.width = c.height = BITMAP
  const g = c.getContext("2d")
  const side = Math.min(im.naturalWidth || BITMAP, im.naturalHeight || BITMAP)
  const sx = ((im.naturalWidth || side) - side) / 2, sy = ((im.naturalHeight || side) - side) / 2
  g.beginPath(); g.arc(BITMAP / 2, BITMAP / 2, BITMAP / 2, 0, 2 * Math.PI); g.clip()
  g.drawImage(im, sx, sy, side, side, 0, 0, BITMAP, BITMAP)
  return c
}
