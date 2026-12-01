import Foundation

/// Reads and drives a web page's own `<audio>` / `<video>` for the browser
/// pill (Audio plan B9, RESEARCH/NV_WEB_AUDIO_PILL_2026_11_26.md §4). Pure
/// Foundation, so MediaLogicTests runs `source` in JavaScriptCore against
/// fixture pages.
///
/// The app still has no bridge into the page: no message handler and no
/// injected interface. The app asks (polls, about every half second) and
/// the script answers with one JSON string. On Apple it runs through
/// `callAsyncJavaScript` in its own content world (`contentWorldName`),
/// which the page's scripts can't see or replace. On Android it runs through
/// `evaluateJavascript` in the main frame.
///
/// `source` is a function expression `(cmd, arg) => JSON`. It must stay
/// byte-for-byte the same as Android's `WebMediaDriver.SOURCE`
/// (`WebMediaDriverParityTest` checks), and it holds no `$` or triple quote
/// so the Kotlin raw string keeps it as is.
///
/// - Which element: the one playing; else the one played furthest (a page
///   paused from the pill is still found). It looks in the page and in
///   same-origin frames. Cross-origin frames (SoundCloud, Spotify embeds)
///   can't be reached and are only counted, so the app can fall back to
///   WebKit's whole-page pause.
/// - Title, artist and art come from the page's Media Session when it sets
///   one (Fountain and most podcast players do), else the page title.
/// - A live stream (`duration` Infinity) has no seek, as the pill's live
///   streams have none.
enum WebMediaDriver {
    enum Command: String {
        case state, play, pause, seekBy, seekTo
    }

    /// Apple's content world for the driver.
    static let contentWorldName = "nv-media"

    /// What the page reports. `duration` is nil when unknown or live.
    struct State: Decodable, Equatable {
        var found: Bool
        var playing: Bool
        /// The element has played at all: a page that never did is closed on
        /// minimize, not kept as a silent pill (Logen 2026-12-01).
        var hasPlayed: Bool
        var currentTime: Double
        var duration: Double?
        var live: Bool
        /// "audio" or "video": a video page plays sound only in the pill.
        var kind: String?
        var title: String
        var artist: String
        var album: String
        var artwork: String?
        var mediaCount: Int
        var crossOriginFrames: Int

        /// Seconds can be skipped: a known, finite length.
        var canSeek: Bool { found && !live && duration != nil }

        static func decode(_ json: String) -> State? {
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(State.self, from: data)
        }
    }

    /// The body for `callAsyncJavaScript(_:arguments:in:contentWorld:)`,
    /// which passes `cmd` and `arg` as variables.
    static let functionBody = "return (" + source + ")(cmd, arg);"

    /// Arguments for `functionBody`.
    static func arguments(_ command: Command, _ seconds: Double? = nil) -> [String: Any] {
        ["cmd": command.rawValue, "arg": seconds.map { $0 as Any } ?? NSNull()]
    }

    /// One self-contained expression, for engines that take a script
    /// (Android's `evaluateJavascript`, tests).
    static func expression(_ command: Command, _ seconds: Double? = nil) -> String {
        let arg = seconds.map { $0.isFinite ? String($0) : "null" } ?? "null"
        return "(" + source + ")(\"" + command.rawValue + "\", " + arg + ")"
    }

    static let source = #"""
(function (cmd, arg) {
  'use strict';
  function collect(doc, out, depth) {
    var els, frames, i, inner;
    try { els = doc.querySelectorAll('audio,video'); } catch (e) { return; }
    for (i = 0; i < els.length; i++) out.push(els[i]);
    if (depth >= 3) return;
    try { frames = doc.querySelectorAll('iframe,frame'); } catch (e) { return; }
    for (i = 0; i < frames.length; i++) {
      inner = null;
      try { inner = frames[i].contentDocument; } catch (e) { inner = null; }
      if (inner) collect(inner, out, depth + 1); else out.crossOrigin += 1;
    }
  }
  function finite(v) { return typeof v === 'number' && isFinite(v) ? v : null; }
  function isPlaying(m) { return !m.paused && !m.ended; }
  function hasPlayed(m) {
    try { return isPlaying(m) || (m.played && m.played.length > 0) || m.currentTime > 0; } catch (e) { return false; }
  }
  function pick(all) {
    var i, best = null;
    for (i = 0; i < all.length; i++) if (isPlaying(all[i])) return all[i];
    for (i = 0; i < all.length; i++) {
      if (hasPlayed(all[i]) && (best === null || (finite(all[i].currentTime) || 0) > (finite(best.currentTime) || 0))) best = all[i];
    }
    return best;
  }
  function area(sizes) {
    var best = 0, parts = String(sizes || '').split(/\s+/), i, wh;
    for (i = 0; i < parts.length; i++) {
      wh = parts[i].toLowerCase().split('x');
      if (wh.length === 2 && (+wh[0]) * (+wh[1]) > best) best = (+wh[0]) * (+wh[1]);
    }
    return best;
  }
  function artwork(md) {
    var list = md && md.artwork, i, best = null, bestArea = -1, a;
    if (!list || !list.length) return null;
    for (i = 0; i < list.length; i++) {
      a = area(list[i] && list[i].sizes);
      if (list[i] && list[i].src && a > bestArea) { best = String(list[i].src); bestArea = a; }
    }
    return best;
  }
  function text(v) { return typeof v === 'string' ? v : ''; }
  var all = [], m, md = null, d, target;
  all.crossOrigin = 0;
  collect(document, all, 0);
  m = pick(all);
  if (m) {
    try {
      if (cmd === 'play') {
        target = m.play();
        if (target && typeof target.then === 'function') target.then(null, function () {});
      } else if (cmd === 'pause') {
        m.pause();
      } else if ((cmd === 'seekBy' || cmd === 'seekTo') && finite(m.duration) !== null && finite(arg) !== null) {
        target = cmd === 'seekBy' ? (finite(m.currentTime) || 0) + arg : arg;
        m.currentTime = Math.max(0, Math.min(m.duration, target));
      }
    } catch (e) {}
  }
  try { md = navigator.mediaSession ? navigator.mediaSession.metadata : null; } catch (e) { md = null; }
  d = m ? m.duration : null;
  return JSON.stringify({
    found: !!m,
    playing: !!m && isPlaying(m),
    hasPlayed: !!m && hasPlayed(m),
    currentTime: m ? (finite(m.currentTime) || 0) : 0,
    duration: m ? finite(d) : null,
    live: !!m && d === Infinity,
    kind: m ? String(m.tagName || '').toLowerCase() : null,
    title: text(md && md.title) || text(document.title),
    artist: text(md && md.artist),
    album: text(md && md.album),
    artwork: artwork(md),
    mediaCount: all.length,
    crossOriginFrames: all.crossOrigin
  });
})
"""#
}
