/// The browser view's page (BrowserViewServer): a muted, control-less video fed through Media Source
/// Extensions from the `stream` response's records (BrowserViewWire). It registers no input handler
/// and sends nothing to the Mac but the one GET for the stream, again after a drop.
enum BrowserViewPage {
    static let html = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>AppShare window</title>
<style>
  :root { color-scheme: dark; }
  html, body { margin: 0; height: 100%; background: #000; color: #d8d8d8;
               font: 15px -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
  video { position: fixed; inset: 0; width: 100%; height: 100%; object-fit: contain; pointer-events: none; }
  #status { position: fixed; left: 50%; bottom: 24px; transform: translateX(-50%); max-width: calc(100% - 32px);
            padding: 8px 14px; border-radius: 8px; background: rgba(40, 40, 40, 0.85); text-align: center; }
  #status[hidden] { display: none; }
</style>
</head>
<body>
<video id="v" muted playsinline autoplay disablepictureinpicture></video>
<div id="status">Connecting…</div>
<script>
"use strict";
const video = document.getElementById("v");
const statusLine = document.getElementById("status");
const MS = window.ManagedMediaSource || window.MediaSource;
const text = new TextDecoder();
let playing = false;

function say(t) { statusLine.textContent = t; statusLine.hidden = !t; }

function concat(a, b) {
  if (!a.length) return b;
  const out = new Uint8Array(a.length + b.length);
  out.set(a); out.set(b, a.length);
  return out;
}

function makeSink(codec) {
  const mime = 'video/mp4; codecs="' + codec + '"';
  if (!MS.isTypeSupported(mime)) {
    say("This browser cannot play HEVC (" + codec + "). Safari, or Chrome on a Mac, can.");
    return Promise.resolve(null);
  }
  return new Promise((resolve) => {
    const ms = new MS();
    const queue = [];
    let sb = null;
    video.disableRemotePlayback = true;
    video.src = URL.createObjectURL(ms);
    const pump = () => {
      if (!sb || sb.updating || !queue.length) return;
      try { sb.appendBuffer(queue.shift()); }
      catch (e) { queue.length = 0; trim(true); }
    };
    const trim = (hard) => {
      const b = sb && sb.buffered;
      if (!b || !b.length || sb.updating) return;
      const keep = hard ? 2 : 10;
      if (video.currentTime - b.start(0) > keep + 10) sb.remove(b.start(0), video.currentTime - keep);
    };
    const chase = () => {
      const b = sb.buffered;
      if (!b.length) return;
      const start = b.start(b.length - 1), end = b.end(b.length - 1);
      if (video.currentTime < start || end - video.currentTime > 1.0) video.currentTime = Math.max(start, end - 0.05);
      video.playbackRate = end - video.currentTime > 0.2 ? 1.25 : 1.0;
      if (video.paused) video.play().catch(() => {});
    };
    ms.addEventListener("sourceopen", () => {
      sb = ms.addSourceBuffer(mime);
      sb.mode = "segments";
      sb.addEventListener("updateend", () => { chase(); trim(false); pump(); });
      resolve({ mime, push(bytes) { queue.push(bytes); pump(); } });
    }, { once: true });
  });
}

async function watch() {
  const path = location.pathname.replace(/\/?$/, "/stream");
  const res = await fetch(path, { cache: "no-store" });
  if (!res.ok || !res.body) {
    say(res.status === 503 ? "Too many browsers are watching this Mac." : "The Mac refused the stream.");
    return true;
  }
  const reader = res.body.getReader();
  let buf = new Uint8Array(0);
  let sink = null;
  playing = false;
  for (;;) {
    const { value, done } = await reader.read();
    if (done) return false;
    buf = concat(buf, value);
    while (buf.length >= 5) {
      const len = ((buf[1] << 24) | (buf[2] << 16) | (buf[3] << 8) | buf[4]) >>> 0;
      if (len > 64 * 1024 * 1024) throw new Error("bad record");
      if (buf.length < 5 + len) break;
      const type = buf[0];
      const body = buf.slice(5, 5 + len);
      buf = buf.slice(5 + len);
      if (type === 1) {
        const n = body[0];
        const codec = text.decode(body.subarray(1, 1 + n));
        if (!sink || sink.mime !== 'video/mp4; codecs="' + codec + '"') sink = await makeSink(codec);
        if (sink) sink.push(body.slice(1 + n));
      } else if (type === 2) {
        if (sink) { sink.push(body); if (!playing) { playing = true; say(""); } }
      } else if (type === 3) {
        if (!playing) say(text.decode(body));
      }
    }
  }
}

async function run() {
  if (!MS) { say("This browser cannot play the stream: it has no Media Source Extensions."); return; }
  for (;;) {
    let refused = false;
    try { refused = await watch(); } catch (e) {}
    if (!refused) say("Reconnecting…");
    await new Promise((r) => setTimeout(r, refused ? 10000 : 2000));
  }
}
run();
</script>
</body>
</html>
"""#
}
