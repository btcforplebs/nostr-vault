import SwiftUI

/// Draws one frame of the river in the globe's own ink: crisp dots and thin
/// lines on the same sky. Notes in are its blue, your
/// messages in Nostr purple, your posts out its orange, your group relays green, and in the middle one white shape: your vault's relay
/// and its mesh devices.
@MainActor
struct RiverPainter {
    let map: RiverMap
    let layout: RiverLayout
    let camera: RiverCamera
    let flights: [RiverScene.Flight]
    let now: TimeInterval
    let current: Double
    let size: CGSize
    let picked: RiverPick?
    /// 0 is the one shape, 1 is open with the devices in it.
    let openness: CGFloat
    var ink = GlobeInk.night
    /// Top of the screen the bar covers: no names under it.
    var topBar: CGFloat = 0

    static let out = Color.orange
    static let group = Color.havenOnline
    /// Nostr purple, as light as a thin line on the night sky needs.
    static let messages = Color(hex: 0xA64DFF)

    private var scale: CGFloat { camera.scale(in: size) }
    /// Dots grow slower than the map, so they stay crisp up close.
    private var grow: CGFloat { pow(scale, 0.45) }
    private var view: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: -12, dy: -12) }

    func draw(in context: inout GraphicsContext) {
        glow(in: &context)
        streams(layout.inflow.filter { !$0.messages }, color: ink.ring, line: 0.24, in: &context) { map.sources[$0].id }
        streams(layout.inflow.filter(\.messages), color: Self.messages, line: 0.85, width: 1.1, in: &context) { map.sources[$0].id }
        streams(layout.outflow, color: Self.out, line: 0.42, in: &context) { map.outlets[$0].id }
        links(in: &context)
        notes(in: &context)
        var names: [CGRect] = []
        shape(in: &context, names: &names)
        groups(in: &context, names: &names)
        outlets(in: &context, names: &names)
        sources(in: &context, names: &names)
    }

    private func screen(_ p: CGPoint) -> CGPoint { camera.screen(p, in: size) }

    private func circle(_ p: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r) }

    /// The current: a slow sideways sway, travelling the way the notes go.
    private func sway(_ p: CGPoint, _ loose: CGFloat, _ phase: CGFloat) -> CGPoint {
        guard loose > 0 else { return p }
        return CGPoint(x: p.x + sin(p.y * 0.021 - CGFloat(current) * 0.6 + phase * 0.22) * 3.2 * loose, y: p.y)
    }

    // MARK: Streams

    private func glow(in context: inout GraphicsContext) {
        let p = screen(layout.core), r = 70 * scale
        context.fill(Path(ellipseIn: circle(p, r)),
                     with: .radialGradient(Gradient(colors: [ink.star.opacity(0.10), .clear]), center: p, startRadius: 0, endRadius: r))
    }

    private func streams(_ strands: [RiverLayout.Strand], color: Color, line faint: Double, width: CGFloat = 0.7,
                         in context: inout GraphicsContext, id: (Int) -> String) {
        var lines = Path(), lit = Path(), small = Path(), big = Path(), litDots = Path()
        let dim = picked != nil
        for strand in strands {
            let isLit = picked?.relay == id(strand.relay)
            var line = Path()
            line.addLines(strand.points.indices.map { screen(sway(strand.points[$0], strand.loose[$0], strand.phase)) })
            if isLit { lit.addPath(line) } else { lines.addPath(line) }
            for (i, person) in strand.people.enumerated() {
                let spot = strand.spot(at: person), p = screen(sway(spot.point, spot.loose, strand.phase))
                guard view.contains(p) else { continue }
                let large = i % 4 == 0, r = (large ? 1.5 : 1.0) * grow
                if isLit { litDots.addEllipse(in: circle(p, r * 1.2)) }
                else if large { big.addEllipse(in: circle(p, r)) }
                else { small.addEllipse(in: circle(p, r)) }
            }
        }
        let fade = dim ? 0.4 : 1
        context.stroke(lines, with: .color(color.opacity(faint * fade)), lineWidth: width)
        context.fill(small, with: .color(color.opacity(0.55 * fade)))
        context.fill(big, with: .color(color.opacity(0.9 * fade)))
        context.stroke(lit, with: .color(color.opacity(max(0.75, faint))), lineWidth: width + 0.4)
        context.fill(litDots, with: .color(color))
    }

    /// The real notes: a bright head and a short tail.
    private func notes(in context: inout GraphicsContext) {
        guard !flights.isEmpty else { return }
        var heads = Path(), tails = Path()
        for flight in flights {
            let strand = layout.inflow[flight.strand]
            let d = CGFloat(now - flight.born) * RiverScene.speed
            func at(_ d: CGFloat) -> CGPoint {
                let spot = strand.spot(at: max(0, d))
                return screen(sway(spot.point, spot.loose, strand.phase))
            }
            let head = at(d)
            guard view.contains(head) else { continue }
            heads.addEllipse(in: circle(head, 2.1 * grow))
            tails.move(to: at(d - 16))
            tails.addLine(to: at(d - 8))
            tails.addLine(to: head)
        }
        context.stroke(tails, with: .color(ink.ring.opacity(0.8)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        context.fill(heads, with: .color(ink.star))
    }

    // MARK: The middle

    /// Thin lines from the shape to your group relays. It is drawn over their ends.
    private func links(in context: inout GraphicsContext) {
        var ties = Path()
        for circle in layout.groups {
            ties.move(to: screen(layout.core))
            ties.addLine(to: screen(circle.center))
        }
        context.stroke(ties, with: .color(Self.group.opacity(0.3)), lineWidth: 0.8)
    }

    /// The one unit in the middle. Closed it is a name; open, your devices.
    private func shape(in context: inout GraphicsContext, names: inout [CGRect]) {
        guard !map.devices.isEmpty else { return }
        let p = screen(layout.core)
        let r = (RiverLayout.shapeRadius + (RiverLayout.openRadius - RiverLayout.shapeRadius) * openness) * scale
        context.fill(Path(ellipseIn: circle(p, r * 1.55)),
                     with: .radialGradient(Gradient(colors: [ink.star.opacity(0.30), .clear]), center: p, startRadius: r * 0.8, endRadius: r * 1.55))
        var ten = Path()
        ten.addLines(RiverLayout.corners(p, r))
        ten.closeSubpath()
        context.fill(ten, with: .color(GlobeSpace.edge))
        context.fill(ten, with: .radialGradient(Gradient(colors: [ink.star.opacity(0.03), ink.star.opacity(0.12)]), center: p, startRadius: 0, endRadius: r))
        context.stroke(ten, with: .color(ink.star), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        names.append(circle(p, r).insetBy(dx: 0, dy: r * 0.05))
        if openness < 1 {
            // Sized with the shape, so the words always fit it.
            var words = context
            words.opacity = Double(max(0, 1 - openness * 2))
            words.draw(Text(Image(systemName: "lock.rectangle.stack")).font(.system(size: 17 * scale, weight: .medium)).foregroundColor(ink.star),
                       at: CGPoint(x: p.x, y: p.y - 24 * scale))
            for (i, line) in RiverMap.middleLines.enumerated() {
                words.draw(Text(line).font(.system(size: 11.5 * scale, weight: .semibold)).foregroundColor(ink.star),
                           at: CGPoint(x: p.x, y: p.y + (2 + 15 * CGFloat(i)) * scale))
            }
        }
        if openness > 0 { devices(in: context) }
    }

    /// Inside the open shape. Only this device's own links: it doesn't know
    /// which of the others reach each other.
    private func devices(in context: GraphicsContext) {
        var context = context
        context.opacity = Double(max(0, openness * 2 - 1))
        let spots = layout.devices.map { screen(RiverLayout.mix(layout.core, $0, openness)) }
        for i in spots.indices.dropFirst() {
            var line = Path()
            line.addLines([spots[0], spots[i]])
            let near = map.devices[i].inReach
            context.stroke(line, with: .color(ink.star.opacity(near ? 0.5 : 0.3)),
                           style: near ? StrokeStyle(lineWidth: 1.1) : StrokeStyle(lineWidth: 1, lineCap: .round, dash: [1, 5]))
        }
        for (i, p) in spots.enumerated() {
            let device = map.devices[i], tint = device.inReach ? ink.star : Color(white: 0.6)
            let r = (i == 0 ? RiverLayout.coreRadius : RiverLayout.deviceRadius) * scale
            let disc = Path(ellipseIn: circle(p, r))
            context.fill(disc, with: .color(GlobeSpace.edge))
            context.fill(disc, with: .color(tint.opacity(device.inReach ? 0.18 : 0.08)))
            context.stroke(disc, with: .color(tint), lineWidth: picked == .device(device.id) ? 2.4 : 1.2)
            context.draw(Text(Image(systemName: device.icon)).font(.system(size: r * 0.85, weight: .medium)).foregroundColor(tint), at: p)
            let name = device.name.count > 14 ? device.name.prefix(13) + "…" : device.name
            context.draw(Text(name).font(.system(size: 5.4 * scale, weight: .semibold)).foregroundColor(ink.star),
                         at: CGPoint(x: p.x, y: p.y + r + 5 * scale))
            context.draw(Text(device.status).font(.system(size: 4.6 * scale)).foregroundColor(ink.star.opacity(0.65)),
                         at: CGPoint(x: p.x, y: p.y + r + 11 * scale))
        }
        let more = map.devices.count - spots.count
        if more > 0 {
            context.draw(Text("and \(more.formatted()) more").font(.system(size: 5 * scale)).foregroundColor(ink.star.opacity(0.65)),
                         at: screen(CGPoint(x: layout.core.x, y: layout.core.y + 78)))
        }
    }

    private func groups(in context: inout GraphicsContext, names: inout [CGRect]) {
        for (i, spot) in layout.groups.enumerated() {
            let relay = map.groupRelays[i], p = screen(spot.center), r = spot.radius * scale
            guard view.insetBy(dx: -r, dy: -r).contains(p) else { continue }
            let ring = Path(ellipseIn: circle(p, r)), isPicked = picked == .groupRelay(relay.id)
            context.fill(ring, with: .color(GlobeSpace.edge))
            context.fill(ring, with: .radialGradient(Gradient(colors: [Self.group.opacity(0.20), Self.group.opacity(0.03)]),
                                                     center: p, startRadius: 0, endRadius: r))
            // Its people, going round inside and never out: a dot each.
            var dots = Path(), bright = Path()
            for (n, member) in relay.people.prefix(120).enumerated() {
                var random = RiverLayout.Seeded(member)
                let lane = CGFloat(n % 3), reach = r * (0.36 + 0.22 * lane) + random.next(in: -0.05...0.05) * r
                let turn = random.next(in: 0...(2 * .pi)) + CGFloat(current) * (0.16 - 0.035 * lane)
                let q = CGPoint(x: p.x + cos(turn) * reach, y: p.y + sin(turn) * reach)
                if n % 4 == 0 { bright.addEllipse(in: circle(q, 1.5 * grow)) } else { dots.addEllipse(in: circle(q, 1.1 * grow)) }
            }
            context.fill(dots, with: .color(Self.group.opacity(0.65)))
            context.fill(bright, with: .color(Self.group))
            context.stroke(ring, with: .color(Self.group.opacity(isPicked ? 1 : 0.85)), lineWidth: isPicked ? 2.4 : 1.2)
            names.append(circle(p, r))
        }
        // One column a side has the space beside it free for longer names.
        let left = stride(from: 0, to: layout.groups.count, by: 2).map { layout.groups[$0].center.x }
        let oneColumn = left.first == left.last
        for (i, spot) in layout.groups.enumerated() {
            let p = screen(spot.center), r = spot.radius * scale
            let relay = map.groupRelays[i], count = relay.groups.count
            label(relay.name, detail: camera.zoom > 1.9 && count > 0 ? RiverMap.count(count, "group", "groups") : nil,
                  at: CGPoint(x: p.x, y: p.y + r + 4), size: camera.zoom > 1.6 ? 14 : 11.5, limit: oneColumn ? max(100, r * 4.2) : r * 3.5, shortens: true,
                  in: &context, names: &names)
        }
    }

    // MARK: The ends

    private func outlets(in context: inout GraphicsContext, names: inout [CGRect]) {
        names += layout.outlets.map { circle(screen($0), 7 * grow) }
        let beside = besideOutlets(7 + 7 * grow, names)
        for (i, spot) in layout.outlets.enumerated() {
            let p = screen(spot), r = 7 * grow, isPicked = picked?.relay == map.outlets[i].id
            guard view.contains(p) else { continue }
            let disc = Path(ellipseIn: circle(p, r))
            context.fill(Path(ellipseIn: circle(p, r * 2.4)),
                         with: .radialGradient(Gradient(colors: [Self.out.opacity(0.35), .clear]), center: p, startRadius: r * 0.5, endRadius: r * 2.4))
            context.fill(disc, with: .color(GlobeSpace.edge))
            context.stroke(disc, with: .color(Self.out), lineWidth: isPicked ? 2.6 : 1.5)
            context.fill(Path(ellipseIn: circle(p, r * 0.42)), with: .color(Self.out))
            label(map.outlets[i].name, at: beside?[i] ?? CGPoint(x: p.x, y: p.y + r + 6), size: 12, must: isPicked, backing: 0.88, in: &context, names: &names)
        }
    }

    /// Every outlet's name beside its dot, where no line passes. Nil when one
    /// has no room there: then all go under, so the row stays even.
    private func besideOutlets(_ gap: CGFloat, _ names: [CGRect]) -> [CGPoint]? {
        var taken = names, out: [CGPoint] = []
        for (i, spot) in layout.outlets.enumerated() {
            let p = screen(spot), half = CGFloat(min(map.outlets[i].name.count, 26)) * 3.1 + 5
            // Off screen it has no name to place.
            guard view.contains(p) else { out.append(p); continue }
            let box = (p.x < size.width / 2 - 1 ? [CGFloat(1), -1] : [-1, 1]).lazy
                .map { CGRect(x: p.x + $0 * (gap + half) - half, y: p.y - 9, width: 2 * half, height: 18) }
                .first { box in
                    box.minX > 2 && box.maxX < size.width - 2 && !taken.contains { $0.intersects(box) }
                        && !crossed(box)
                }
            guard let box else { return nil }
            taken.append(box)
            out.append(CGPoint(x: box.midX, y: p.y - 7.5))
        }
        return out
    }

    /// Whether a line out passes through `box`, checked in the map's own points.
    private func crossed(_ box: CGRect) -> Bool {
        let a = camera.world(box.origin, in: size), b = camera.world(CGPoint(x: box.maxX, y: box.maxY), in: size)
        for strand in layout.outflow {
            for p in strand.points where p.y >= a.y && p.y <= b.y && p.x >= a.x && p.x <= b.x { return true }
        }
        return false
    }

    private func sources(in context: inout GraphicsContext, names: inout [CGRect]) {
        var faint = Path()
        let dim = picked != nil ? 0.5 : 1
        for (i, spot) in layout.sources.enumerated() {
            let source = map.sources[i], p = screen(spot), isPicked = picked?.relay == source.id
            guard view.contains(p) else { continue }
            let r = (1.5 + min(4.5, sqrt(CGFloat(source.people.count)) * 0.42)) * grow
            guard source.flows || isPicked else {
                faint.addEllipse(in: circle(p, r))
                continue
            }
            let a = isPicked ? 1 : dim, tint = source.messages && !source.reading ? Self.messages : ink.ring
            context.fill(Path(ellipseIn: circle(p, r * 2.6)),
                         with: .radialGradient(Gradient(colors: [tint.opacity(0.4 * a), .clear]), center: p, startRadius: 0, endRadius: r * 2.6))
            context.fill(Path(ellipseIn: circle(p, r)), with: .color(tint.opacity(a)))
            // Orange round a relay you post to as well: it is at both ends.
            if source.postsHere || isPicked {
                context.stroke(Path(ellipseIn: circle(p, r + 3)), with: .color((source.postsHere ? Self.out : tint).opacity(a)), lineWidth: 1.4)
            }
        }
        context.fill(faint, with: .color(ink.haze.opacity(0.42 * dim)))
        // Every dot in sight, streaming or not: no name sits on one.
        let dots = layout.sources.indices.map { (center: screen(layout.sources[$0]), radius: RiverLayout.dotRadius(map.sources[$0]) * grow) }
            .filter { view.contains($0.center) }
        let page = CGRect(x: 0, y: topBar, width: size.width, height: size.height - topBar)
        // Most used first, so they get the room.
        for (i, spot) in layout.sources.enumerated() where map.sources[i].flows || camera.zoom > 1.5 || picked?.relay == map.sources[i].id {
            let source = map.sources[i], p = screen(spot)
            guard view.contains(p) else { continue }
            let people = camera.zoom > 1.9 && !source.people.isEmpty ? RiverMap.count(source.people.count, "person", "people") : nil
            let others = names
            label(source.name, detail: people, at: p, size: 12, opacity: source.flows ? 1 : 0.6, backing: source.flows ? 0.5 : 0, in: &context, names: &names) {
                // A stream leaves its relay downward, so its name goes above.
                RiverLayout.namePlate($0, at: p, radius: RiverLayout.dotRadius(source) * grow, dots: dots, names: others, in: page, under: !source.flows)
            }
        }
    }

    /// A name, only where it covers nothing already drawn. `plate` finds the
    /// spot for its size, or says there is none.
    private func label(_ text: String, detail: String? = nil, at p: CGPoint, size points: CGFloat, limit: CGFloat = 170,
                       opacity: Double = 1, must: Bool = false, backing: Double = 0, shortens: Bool = false,
                       in context: inout GraphicsContext, names: inout [CGRect], plate: ((CGSize) -> CGRect?)? = nil) {
        var p = p
        guard plate != nil || p.y > topBar || must, p.y < size.height else { return }
        func resolve(_ words: String) -> GraphicsContext.ResolvedText {
            context.resolve(Text(words).font(.system(size: points, weight: .semibold)).foregroundColor(ink.label.opacity(0.95 * opacity)))
        }
        let whole = text.count > 26 ? text.prefix(25) + "…" : text
        var name = resolve(whole), box = name.measure(in: CGSize(width: 400, height: 40))
        if shortens, box.width > max(limit, 64) {
            let fits = Int(CGFloat(whole.count) * max(limit, 64) / box.width) - 2
            name = resolve(whole.prefix(max(3, fits)).trimmingCharacters(in: .whitespaces) + "…")
            box = name.measure(in: CGSize(width: 400, height: 40))
        }
        guard box.width <= max(limit, 64) || must else { return }
        let under = detail.map {
            context.resolve(Text($0).font(.system(size: points - 2)).foregroundColor(ink.label.opacity(0.62 * opacity)))
        }
        let second = under?.measure(in: CGSize(width: 400, height: 40)) ?? .zero
        let width = max(box.width, second.width)
        if let plate {
            guard let spot = plate(CGSize(width: width, height: box.height + second.height)) else { return }
            p = CGPoint(x: spot.midX, y: spot.minY + 2)
        } else if p.x >= 0, p.x <= size.width {
            // The name of something at the edge moves in rather than going missing.
            p.x = min(max(p.x, width / 2 + 4), size.width - width / 2 - 4)
        }
        let frame = CGRect(x: p.x - width / 2, y: p.y, width: width, height: box.height + second.height)
        guard plate != nil || must || (frame.minX > 2 && frame.maxX < size.width - 2 && !names.contains { $0.intersects(frame) }) else { return }
        names.append(frame)
        if backing > 0 {
            context.fill(Path(roundedRect: frame.insetBy(dx: -5, dy: -2), cornerRadius: 6), with: .color(GlobeSpace.edge.opacity(backing * opacity)))
        }
        var shaded = context
        shaded.addFilter(.shadow(color: .black, radius: 2))
        shaded.draw(name, at: CGPoint(x: p.x, y: p.y), anchor: .top)
        if let under { shaded.draw(under, at: CGPoint(x: p.x, y: p.y + box.height), anchor: .top) }
    }
}
