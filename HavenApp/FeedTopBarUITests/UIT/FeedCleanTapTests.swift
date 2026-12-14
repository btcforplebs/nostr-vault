import XCTest

/// A post opens only on a clean tap (Logen 2026-12-13): a touch that lands
/// while the feed coasts, or one that slides, never opens one; a still tap on
/// a still list does, at once, even right after the list stopped (12-14). Touches are synthesized in one record with the fling,
/// so they land mid-coast (XCUITest's own taps wait for the list to rest).
/// The app's Debug build logs each touch it judged ("clean tap:" in the
/// `com.havenapp.relay` / `CleanTap` log) as proof of where it landed.
/// Stills go to `TEST_RUNNER_TOPBAR_SHOTS`.
final class FeedCleanTapTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var npub: String { env["TOPBAR_NPUB"] ?? "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6" }
    private var shots: String? { env["TOPBAR_SHOTS"] }
    private var app: XCUIApplication!

    func testCoastTouchesNeverOpenStillTapsDo() throws {
        app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: npub)
        dismissTips()
        if let feed = env["TOPBAR_FEED"] { _ = FeedUITestDriving.pick(feed, in: app); dismissTips() }
        XCTAssertTrue(waitForLines(8), "feed never filled")
        sleep(3)
        dismissTips()
        XCTAssertFalse(leftFeed(), "feed screen already shows a navigation bar")
        shot("0-feed")
        let size = app.windows.firstMatch.frame.size
        let x = size.width * 0.5

        // 1. Mid-coast: a fling, then a finger lands while it coasts.
        print("CLEANTAP phase coast \(Date().timeIntervalSince1970)")
        var coastOpens = 0
        let delays: [Double] = [0.15, 0.25, 0.35, 0.5, 0.7, 0.9]
        for (i, delay) in delays.enumerated() {
            for slide in [0.0, 4.0] {
                let before = openCount()
                let fling = finger(CGPoint(x: x, y: size.height * 0.75), at: 0,
                                   to: CGPoint(x: x, y: size.height * 0.35), over: 0.08)
                let touch = finger(CGPoint(x: x, y: size.height * 0.5), at: 0.08 + delay,
                                   to: CGPoint(x: x, y: size.height * 0.5 + slide), over: 0.06)
                try TouchSynth.play([fling, touch])
                if i == 2 && slide == 0 { shot("1-mid-coast-touch") }
                sleep(3)
                let opened = openCount() > before || leftFeed()
                if opened { coastOpens += 1; backToFeed() }
                print("CLEANTAP coast delay=\(delay) slide=\(slide) opened=\(opened)")
            }
        }
        print("CLEANTAP coast opens \(coastOpens)/\(delays.count * 2)")
        XCTAssertEqual(coastOpens, 0, "a touch during a coast opened a post")

        print("CLEANTAP phase still \(Date().timeIntervalSince1970)")
        // 2. A still list: a slide never opens, a still tap does.
        var slideOpens = 0, tapOpens = 0, taps = 0
        for slide in [4.0, 6.0, 3.0] {
            sleep(2)
            guard let line = closedLine() else { continue }
            let before = openSignature()
            try TouchSynth.play([finger(line, at: 0, to: CGPoint(x: line.x, y: line.y + slide), over: 0.08)])
            sleep(3)
            let opened = openSignature() != before || leftFeed()
            if opened { slideOpens += 1; backToFeed() }
            print("CLEANTAP still slide=\(slide) opened=\(opened)")
        }
        XCTAssertEqual(slideOpens, 0, "a sliding touch opened a post")

        for n in 0..<3 {
            if n > 0 { app.swipeUp(velocity: .slow) }
            sleep(2)
            guard let line = closedLine() else { continue }
            taps += 1
            let before = openSignature()
            if n == 0 { shot("2-before-still-tap") }
            try TouchSynth.play([finger(line, at: 0, to: line, over: 0.06)])
            // Straight after the tap: no tinted box on the line (Logen 12-14).
            if n == 0 { shot("2b-at-tap") }
            sleep(3)
            let pushed = leftFeed()
            let opened = openSignature() != before || pushed
            if opened { tapOpens += 1 }
            if n == 0 { shot("3-after-still-tap") }
            if pushed { backToFeed() }
            print("CLEANTAP still tap opened=\(opened)")
        }
        print("CLEANTAP still taps opened \(tapOpens)/\(taps), slides opened \(slideOpens)/3")
        XCTAssertGreaterThan(taps, 0, "no closed line to tap")
        XCTAssertEqual(tapOpens, taps, "a clean tap on a still list did not open")

        // 3. No wait (12-14): a tap 0.15 s after a drag stops still opens,
        // and a line opened in place pushes its thread on the next tap.
        print("CLEANTAP phase quick \(Date().timeIntervalSince1970)")
        var quickOpens = 0, quick = 0, pushes = 0
        for n in 0..<3 {
            backToFeed()
            var found: CGPoint?
            for _ in 0..<4 where found == nil {
                app.swipeUp(velocity: .slow); sleep(2)
                found = closedLine()
            }
            guard let line = found else { continue }
            quick += 1
            let before = bars()
            // Down 30 pt and back, held still, so the list moves and stops
            // where it was without a coast.
            let drag = finger(CGPoint(x: x, y: size.height * 0.4), at: 0,
                              to: CGPoint(x: x, y: size.height * 0.4 + 30), over: 0.15)
            drag.movePoints += [NSValue(cgPoint: CGPoint(x: x, y: size.height * 0.4))]
            drag.moveTimes += [NSNumber(value: 0.3)]
            drag.liftAt = 0.45
            try TouchSynth.play([drag])
            try TouchSynth.play([finger(line, at: 0, to: line, over: 0.06)])
            sleep(3)
            // The drag shifts the layout a few points; an open adds an action bar.
            let pushed = leftFeed()
            let newBar = bars().first { y in !before.contains { abs($0 - y) < 25 } }
            let opened = newBar != nil || pushed
            if opened { quickOpens += 1 }
            print("CLEANTAP quick tap opened=\(opened)")
            if pushed { backToFeed(); continue }
            guard let bar = newBar, n < 2 else { continue }
            // The action bar's blank right end (its trailing spacer): the
            // body above runs the card's full width, so a photo can sit there.
            let body = CGPoint(x: size.width * 0.85, y: bar + 16)
            try TouchSynth.play([finger(body, at: 0, to: body, over: 0.06)])
            sleep(3)
            if n == 0 { shot("4-pushed") }
            if leftFeed() { pushes += 1 }
            backToFeed()
            print("CLEANTAP push tap pushed=\(pushes)")
        }
        print("CLEANTAP quick taps opened \(quickOpens)/\(quick), pushes \(pushes)")
        XCTAssertGreaterThan(quick, 0, "no closed line to tap")
        XCTAssertEqual(quickOpens, quick, "a tap right after the list stopped did not open")
        XCTAssertGreaterThan(pushes, 0, "an opened line never pushed its thread")
    }

    /// The threaded line's link chip (#3616) still opens its link, not the line.
    func testThreadedLinkChipStillTaps() throws {
        app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.launch()
        FeedUITestDriving.setUpReadOnlyIfNeeded(app, npub: npub)
        dismissTips()
        if let feed = env["TOPBAR_FEED"] { _ = FeedUITestDriving.pick(feed, in: app); dismissTips() }
        XCTAssertTrue(waitForLines(8), "feed never filled")
        let chips = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Open link to'"))
        var chip: XCUIElement?
        for _ in 0..<25 {
            chip = chips.allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 140 }
            if chip != nil { break }
            app.swipeUp(velocity: .slow); sleep(2)
        }
        let found = try XCTUnwrap(chip, "no link chip in reach")
        sleep(2)
        shot("4-link-chip")
        let before = openCount()
        print("CLEANTAP chip \(found.label)")
        found.tap()
        sleep(4)
        shot("5-link-opened")
        XCTAssertEqual(openCount(), before, "the chip tap opened the line")
        XCTAssertFalse(FeedUITestDriving.feedPicker(app).isHittable, "no browser came up over the feed")
    }

    // MARK: - Helpers

    private func finger(_ start: CGPoint, at: Double, to end: CGPoint, over: Double) -> TouchSynthFinger {
        let f = TouchSynthFinger()
        f.start = start
        f.at = at
        if start == end {
            f.movePoints = []; f.moveTimes = []
        } else {
            // A few steps, so the app sees a slide, not a jump.
            let steps = 4
            f.movePoints = (1...steps).map { s in
                let t = CGFloat(s) / CGFloat(steps)
                return NSValue(cgPoint: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            }
            f.moveTimes = (1...steps).map { NSNumber(value: at + over * Double($0) / Double(steps)) }
        }
        f.liftAt = at + over + 0.01
        return f
    }

    /// Lines opened in place carry a Reply button; closed ones don't.
    private func openCount() -> Int {
        app.buttons.matching(identifier: "Reply").count
    }

    /// Where the open lines sit. Opening one line can close another, so on
    /// a still list a changed layout, not the count, shows an open.
    private func openSignature() -> [Int] {
        app.buttons.matching(identifier: "Reply").allElementsBoundByIndex.map { Int($0.frame.minY) }
    }

    /// Where the action bars sit. The drag before a quick tap moves them a
    /// few points; an open adds one (and may scroll the rest).
    private func bars() -> [CGFloat] {
        app.buttons.matching(identifier: "Reply").allElementsBoundByIndex.map { $0.frame.minY }
    }

    /// A pushed thread page has a navigation bar with a back button; the
    /// feed draws its own bar (which folds away while scrolled, so the
    /// feed picker can't tell).
    private func leftFeed() -> Bool { app.buttons["Back"].firstMatch.exists }

    /// First-run tips, and the system's notification prompt, sit over the
    /// feed and take touches.
    private func dismissTips() {
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            .buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        if prompt.waitForExistence(timeout: 2) { prompt.tap(); sleep(1) }
        for _ in 0..<6 {
            let skip = app.buttons["Skip"].firstMatch
            guard skip.exists && skip.isHittable else { return }
            skip.tap(); sleep(1)
        }
    }

    private func backToFeed() {
        let back = app.buttons["Back"].firstMatch
        if back.exists { back.tap(); sleep(2) }
        // A link's browser or a profile sheet (a stray tap on a name).
        for name in ["Done", "Close"] where app.buttons[name].firstMatch.exists {
            app.buttons[name].firstMatch.tap(); sleep(2)
        }
        // A post opened as a sheet: pull it down.
        if !FeedUITestDriving.feedPicker(app).exists {
            let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
            top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 600)))
            sleep(2)
        }
    }

    /// A closed line near the middle of the screen, away from the bars.
    private func closedLine() -> CGPoint? {
        let h = app.windows.firstMatch.frame.height
        let w = app.windows.firstMatch.frame.width
        guard let snap = try? app.snapshot() else { return nil }
        var found: [CGRect] = []
        func walk(_ s: XCUIElementSnapshot) {
            if s.elementType == .button, s.frame.width > w * 0.7, s.frame.height > 28, s.frame.height < 200,
               s.frame.minY > h * 0.2, s.frame.maxY < h * 0.85, s.label.count > 20,
               !s.label.hasPrefix("Open thread"), !s.label.hasPrefix("Show") {
                found.append(s.frame)
            }
            s.children.forEach(walk)
        }
        walk(snap)
        guard let f = found.first else { return nil }
        // On the text, under the name (a name tap opens the profile).
        return CGPoint(x: f.midX, y: f.minY + min(f.height * 0.6, 40))
    }

    /// Feed lines: wide buttons with a real label (skeletons have none).
    private func lineCount() -> Int {
        let w = app.windows.firstMatch.frame.width
        guard let snap = try? app.snapshot() else { return 0 }
        var n = 0
        func walk(_ s: XCUIElementSnapshot) {
            if s.elementType == .button, s.frame.width > w * 0.7, s.label.count > 20 { n += 1 }
            s.children.forEach(walk)
        }
        walk(snap)
        return n
    }

    private func waitForLines(_ n: Int) -> Bool {
        for _ in 0..<90 {
            if lineCount() >= n { return true }
            sleep(2)
        }
        return false
    }

    private func shot(_ name: String) {
        guard let dir = shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("clean-tap-\(name).png"))
    }
}
