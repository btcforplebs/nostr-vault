package com.nostrvault.ui.screens.browser

/**
 * Reads and drives a web page's own `<audio>` / `<video>` for the browser pill (Audio plan B9,
 * RESEARCH/NV_WEB_AUDIO_PILL_2026_11_26.md section 4). iOS: `WebMediaDriver.swift`.
 *
 * No bridge into the page: the app polls with [WebMediaDriver.expression] through `evaluateJavascript` (main frame)
 * and the script answers with one JSON string (`found`, `playing`, `hasPlayed`, `currentTime`, `duration`, `live`,
 * `kind`, `title`, `artist`, `album`, `artwork`, `mediaCount`, `crossOriginFrames`).
 *
 * [SOURCE] must stay byte-for-byte the same as the Swift `WebMediaDriver.source`; `WebMediaDriverParityTest`
 * checks. Its behaviour is tested once, on the Swift side, in JavaScriptCore against fixture pages.
 */
internal object WebMediaDriver {
    enum class Command(val js: String) { STATE("state"), PLAY("play"), PAUSE("pause"), SEEK_BY("seekBy"), SEEK_TO("seekTo") }

    /** One self-contained expression for `evaluateJavascript`. */
    fun expression(command: Command, seconds: Double? = null): String {
        val arg = seconds?.takeIf { it.isFinite() }?.toString() ?: "null"
        return "(" + SOURCE + ")(\"" + command.js + "\", " + arg + ")"
    }

    const val SOURCE = """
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
"""
}
