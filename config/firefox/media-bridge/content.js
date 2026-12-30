/*
 * Signal Media Session Bridge — content script.
 * Runs in every frame at document_start. Reads the page's real
 * navigator.mediaSession through Firefox's Xray wrapper (wrappedJSObject /
 * exportFunction) and observes <video>/<audio> elements, then reports the
 * result to the background script. No <script> is injected into the page, so
 * strict CSP sites work too.
 */
"use strict";

(() => {
  if (window.__signalMediaBridgeHooked) return;
  window.__signalMediaBridgeHooked = true;

  const browser = globalThis.browser ?? chrome;
  const XRAY = typeof exportFunction === "function";
  if (!XRAY) return; // Firefox-family only; Chromium has native MPRIS support.
  const win = window.wrappedJSObject;

  const handlers = Object.create(null);
  let positionState = null; // {duration, position, rate, at}

  function pageMediaSession() {
    try { return win && win.navigator ? win.navigator.mediaSession : null; }
    catch (_) { return null; }
  }

  function readMetadata() {
    try {
      const ms = pageMediaSession();
      const md = ms && ms.metadata;
      if (!md) return null;
      const artwork = [];
      try {
        const aw = md.artwork;
        if (aw && aw.length) {
          for (let i = 0; i < aw.length; i++) {
            artwork.push({
              src: String(aw[i].src || ""),
              sizes: String(aw[i].sizes || ""),
            });
          }
        }
      } catch (_) {}
      return {
        title: String(md.title || ""),
        artist: String(md.artist || ""),
        album: String(md.album || ""),
        artwork,
        playbackState: String((ms && ms.playbackState) || "none"),
      };
    } catch (_) {
      return null;
    }
  }

  let hookRetries = 0;
  function patchMediaSession() {
    const ms = pageMediaSession();
    if (!ms) return false;

    try {
      const orig = ms.setActionHandler.bind(ms);
      ms.setActionHandler = exportFunction(function(action, handler) {
        try {
          if (handler) handlers[action] = handler;
          else delete handlers[action];
        } catch (_) {}
        scheduleNotify();
        return orig(action, handler);
      }, win);
    } catch (_) {}

    try {
      const proto = win.MediaSession && win.MediaSession.prototype;
      const d = proto && Object.getOwnPropertyDescriptor(proto, "metadata");
      if (d && d.get && d.set) {
        Object.defineProperty(proto, "metadata", {
          configurable: true,
          get: d.get,
          set: exportFunction(function(v) {
            d.set.call(this, v);
            scheduleNotify();
          }, win),
        });
      }
    } catch (_) {}

    try {
      const proto = win.MediaSession && win.MediaSession.prototype;
      const d = proto && Object.getOwnPropertyDescriptor(proto, "playbackState");
      if (d && d.get && d.set) {
        Object.defineProperty(proto, "playbackState", {
          configurable: true,
          get: d.get,
          set: exportFunction(function(v) {
            d.set.call(this, v);
            scheduleNotify();
          }, win),
        });
      }
    } catch (_) {}

    try {
      const orig = ms.setPositionState && ms.setPositionState.bind(ms);
      if (orig) {
        ms.setPositionState = exportFunction(function(st) {
          try {
            if (st) {
              positionState = {
                duration: Number(st.duration) || 0,
                position: Number(st.position) || 0,
                rate: Number(st.playbackRate) || 1,
                at: Date.now(),
              };
            } else {
              positionState = null;
            }
          } catch (_) {}
          scheduleNotify();
          return orig(st);
        }, win);
      }
    } catch (_) {}
    return true;
  }

  patchMediaSession();
  if (!patchMediaSession()) {
    // Some pages expose mediaSession only after the global object settles.
    const retry = () => {
      if (patchMediaSession()) return;
      if (++hookRetries < 20) setTimeout(retry, 50);
    };
    setTimeout(retry, 0);
  }

  // ---- media element observation ------------------------------------------
  const HOOKED = new WeakSet();
  const BUFFERING = new WeakSet();
  let positionTimer = null;

  function allMedia() {
    try { return Array.from(document.querySelectorAll("video, audio")); }
    catch (_) { return []; }
  }

  function anyElementPlaying() {
    return allMedia().some((m) => !m.paused && !m.ended &&
      !!(m.currentSrc || m.src));
  }

  function startTicker() {
    if (positionTimer) return;
    positionTimer = setInterval(() => {
      if (!anyElementPlaying()) stopTicker();
      scheduleNotify();
    }, 1000);
  }

  function stopTicker() {
    if (!positionTimer) return;
    clearInterval(positionTimer);
    positionTimer = null;
  }

  function onMediaEvent(ev) {
    const t = ev.type;
    if (t === "waiting") BUFFERING.add(ev.target);
    if (["playing", "pause", "ended", "emptied"].includes(t)) BUFFERING.delete(ev.target);
    if (t === "play" || t === "playing") startTicker();
    if ((t === "pause" || t === "ended" || t === "emptied") && !anyElementPlaying()) {
      stopTicker();
    }
    scheduleNotify();
  }

  function hookMedia(m) {
    if (HOOKED.has(m)) return;
    HOOKED.add(m);
    ["play", "pause", "playing", "durationchange", "seeked", "volumechange",
     "ended", "loadedmetadata", "ratechange", "emptied", "waiting"]
      .forEach((ev) => m.addEventListener(ev, onMediaEvent, true));
    if (!m.paused && !m.ended && (m.currentSrc || m.src)) startTicker();
  }

  function scanMedia() {
    allMedia().forEach(hookMedia);
  }

  const obs = new MutationObserver((muts) => {
    let found = false;
    for (const mu of muts) {
      if (mu.addedNodes) {
        mu.addedNodes.forEach((n) => {
          if (n.nodeType !== 1) return;
          if (n.tagName === "VIDEO" || n.tagName === "AUDIO") {
            hookMedia(n); found = true;
          }
          if (typeof n.querySelectorAll === "function") {
            n.querySelectorAll("video, audio").forEach((c) => { hookMedia(c); found = true; });
          }
        });
      }
    }
    if (found) scheduleNotify();
  });

  function observeMedia() {
    if (document.documentElement) {
      obs.observe(document.documentElement, {
        childList: true, subtree: true,
      });
    }
  }

  scanMedia();
  observeMedia();
  document.addEventListener("DOMContentLoaded", () => {
    scanMedia();
    observeMedia();
    scheduleNotify();
  }, { once: true });

  // ---- track assembly ------------------------------------------------------
  function parseSizeArea(s) {
    if (!s) return 0;
    if (s === "any") return Number.MAX_SAFE_INTEGER;
    const m = /(\d+)x(\d+)/.exec(s);
    return m ? Number(m[1]) * Number(m[2]) : 0;
  }

  function usableArtwork(url) {
    return typeof url === "string" && /^(https?:|data:image\/)/i.test(url) &&
      url.length <= (/^data:/i.test(url) ? 384 * 1024 : 8192) ? url : "";
  }

  function bestArtwork(artwork) {
    if (!artwork || !artwork.length) return "";
    const items = artwork.filter((a) => usableArtwork(a.src));
    if (!items.length) return "";
    let best = items[0];
    let area = parseSizeArea(best.sizes);
    for (let i = 1; i < items.length; i++) {
      const a = parseSizeArea(items[i].sizes);
      if (a > area) { area = a; best = items[i]; }
    }
    return best.src || "";
  }

  function faviconUrl() {
    try {
      const links = Array.from(document.querySelectorAll('link[rel~="icon"]'));
      const usable = links.filter((l) => usableArtwork(l.href));
      if (!usable.length) return "";
      let best = usable[0];
      let area = parseSizeArea(best.getAttribute("sizes"));
      for (const l of usable) {
        const a = parseSizeArea(l.getAttribute("sizes"));
        if (a > area) { area = a; best = l; }
      }
      return best.href || "";
    } catch (_) { return ""; }
  }

  function elementDuration(m) {
    if (!m) return 0;
    const d = m.duration;
    if (Number.isFinite(d) && d > 0) return d;
    if (d === Infinity) return 0;
    try {
      const s = m.seekable;
      if (s && s.length > 0) {
        const e = s.end(s.length - 1);
        if (Number.isFinite(e) && e > 0) return e;
      }
    } catch (_) {}
    return 0;
  }

  function pickElement() {
    const all = allMedia();
    if (!all.length) return null;
    let pool = all.filter((m) => {
      const src = m.currentSrc || m.src;
      return !!src && (elementDuration(m) > 0 || m.readyState > 0 || !m.paused);
    });
    if (!pool.length) return null;
    const audible = pool.filter((m) => !m.muted && m.volume > 0);
    if (audible.length) pool = audible;
    const playing = pool.find((m) => !m.paused && !m.ended && !BUFFERING.has(m));
    if (playing) return playing;
    pool.sort((a, b) =>
      (b.videoWidth || 0) * (b.videoHeight || 0) -
      (a.videoWidth || 0) * (a.videoHeight || 0));
    return pool[0];
  }

  function buildTrack() {
    const meta = readMetadata();
    const el = pickElement();
    const hasMeta = !!(meta && (meta.title || meta.artist || meta.album));

    let title = (meta && meta.title) || "";
    if (!title && el) title = (document.title || "").trim() || location.hostname || "";
    const artist = (meta && meta.artist) || "";
    const album = (meta && meta.album) || "";

    const ed = elementDuration(el);
    let duration = ed;
    if (!duration && positionState && Number.isFinite(positionState.duration) &&
        positionState.duration > 0) {
      duration = positionState.duration;
    }

    let artUrl = (meta && bestArtwork(meta.artwork)) || "";
    if (!artUrl && el && el.poster) artUrl = usableArtwork(el.poster);
    if (!artUrl) artUrl = faviconUrl();
    artUrl = usableArtwork(artUrl);

    const msPlaying = !!(meta && meta.playbackState === "playing");
    let position = 0, rate = 1, looping = false, volume = 1, playing = msPlaying;
    if (el) {
      position = Number.isFinite(el.currentTime) ? el.currentTime : 0;
      rate = Number.isFinite(el.playbackRate) && el.playbackRate > 0 ? el.playbackRate : 1;
      looping = !!el.loop;
      volume = Number.isFinite(el.volume) ? (el.muted ? 0 : el.volume) : 1;
      playing = !el.paused && !el.ended && !BUFFERING.has(el);
    } else if (positionState) {
      const elapsed = msPlaying ? Math.max(0, Date.now() - positionState.at) / 1000 : 0;
      position = (positionState.position || 0) + elapsed * (positionState.rate || 1);
      rate = positionState.rate || 1;
      if (duration > 0) position = Math.max(0, Math.min(duration, position));
    }

    const hasRealMedia = !!el && (duration >= 3 || el.duration === Infinity);
    if (!hasMeta && !hasRealMedia) return null;

    const canSeek = el
      ? !!(el.seekable && el.seekable.length)
      : !!(handlers.seekto || handlers.seekforward || handlers.seekbackward);

    return {
      title, artist, album, artUrl,
      pageUrl: location.href,
      sourceId: String(el ? (el.currentSrc || el.src || "") : "").slice(0, 8192),
      duration, position, playing,
      seeked: false,
      volume, rate, looping,
      canSeek,
      canGoNext: !!handlers.nexttrack,
      canGoPrevious: !!handlers.previoustrack,
      canSetVolume: !!el,
      canSetRate: false,
      canSetLoop: !!el,
    };
  }

  function shouldReport(track, el) {
    if (!track) return false;
    if (track.title || track.artist || track.album) return true;
    if (!el) return false;
    if (track.volume === 0) return false;
    return el.duration === Infinity || track.duration >= 3;
  }

  // ---- reporting -----------------------------------------------------------
  let lastKey = "";
  let lastSent = null;
  let reported = false;
  let documentActive = true;
  let notifyTimer = null;
  const documentId = `${Date.now()}:${Math.random()}`;

  function trackKey(t) {
    return JSON.stringify([
      t.title, t.artist, t.album, t.artUrl, t.pageUrl, t.sourceId,
      Math.round(t.duration * 10), t.playing, Math.round(t.volume * 100),
      Math.round(t.rate * 100), t.looping, t.canSeek, t.canGoNext,
      t.canGoPrevious, t.canSetVolume, t.canSetRate, t.canSetLoop,
    ]);
  }

  function notify() {
    if (!documentActive) return;
    const el = pickElement();
    const track = buildTrack();
    if (track && shouldReport(track, el)) {
      const now = Date.now();
      const predicted = lastSent
        ? lastSent.position + (lastSent.playing
          ? (now - lastSent.at) / 1000 * lastSent.rate : 0)
        : track.position;
      const drifted = !!lastSent && Math.abs(track.position - predicted) > 1.0;
      const key = trackKey(track);
      if (key === lastKey && !drifted) return;
      lastKey = key;
      lastSent = {
        position: track.position, playing: track.playing,
        rate: track.rate, at: now,
      };
      reported = true;
      track.seeked = drifted;
      browser.runtime.sendMessage({ kind: "update", track, documentId }).catch(() => {});
    } else if (reported) {
      reported = false;
      lastKey = "";
      lastSent = null;
      browser.runtime.sendMessage({ kind: "remove", documentId }).catch(() => {});
    }
  }

  function scheduleNotify() {
    if (notifyTimer) return;
    notifyTimer = setTimeout(() => {
      notifyTimer = null;
      notify();
    }, 80);
  }

  // ---- commands from the host ---------------------------------------------
  function callHandler(name, detail = {}) {
    const h = handlers[name];
    if (!h) return false;
    try {
      const arg = Object.assign({}, detail, { action: name });
      const pageArg = typeof cloneInto === "function" ? cloneInto(arg, win) : arg;
      const result = h(pageArg);
      if (result && typeof result.then === "function") result.catch(() => {});
      return true;
    } catch (_) {
      return false;
    }
  }

  function seekElement(m, position) {
    if (!m || !Number.isFinite(position)) return;
    try {
      const ranges = m.seekable;
      if (!ranges || !ranges.length) return;
      const start = ranges.start(0);
      const end = ranges.end(ranges.length - 1);
      m.currentTime = Math.max(start, Math.min(end, position));
    } catch (_) {}
  }

  function handleCommand(action, value) {
    const el = pickElement();
    switch (action) {
      case "play": {
        if (!callHandler("play")) el?.play().catch(() => {});
        break;
      }
      case "pause": {
        if (!callHandler("pause")) el?.pause();
        break;
      }
      case "playpause": {
        const meta = readMetadata();
        const playing = el ? (!el.paused && !el.ended)
          : !!(meta && meta.playbackState === "playing");
        handleCommand(playing ? "pause" : "play");
        return;
      }
      case "stop": {
        if (!callHandler("stop")) {
          if (el) {
            el.pause();
            try { el.currentTime = 0; } catch (_) {}
          }
        }
        break;
      }
      case "next":
        callHandler("nexttrack");
        break;
      case "previous":
        callHandler("previoustrack");
        break;
      case "raise":
        break;
      case "seek": {
        if (typeof value === "number" && Number.isFinite(value)) {
          if (el) seekElement(el, (el.currentTime || 0) + value);
          else callHandler(value < 0 ? "seekbackward" : "seekforward",
            { seekOffset: Math.abs(value) });
        }
        break;
      }
      case "setposition": {
        if (typeof value === "number" && Number.isFinite(value)) {
          if (el) seekElement(el, value);
          else callHandler("seekto", { seekTime: value });
        }
        break;
      }
      case "setvolume": {
        if (el && typeof value === "number" && Number.isFinite(value)) {
          try {
            el.volume = Math.max(0, Math.min(1, value));
            el.muted = value <= 0;
          } catch (_) {}
        }
        break;
      }
      case "setrate": {
        if (el && typeof value === "number" && Number.isFinite(value) && value > 0) {
          try { el.playbackRate = value; } catch (_) {}
        }
        break;
      }
      case "setloop": {
        if (el && typeof value === "number") {
          try { el.loop = value > 0.5; } catch (_) {}
        }
        break;
      }
      case "__resync":
        lastKey = "";
        lastSent = null;
        reported = false;
        notify();
        return;
    }
    scheduleNotify();
  }

  browser.runtime.onMessage.addListener((msg) => {
    if (!msg) return;
    if (msg.kind === "signal-media-command") {
      handleCommand(msg.action, msg.value);
    } else if (msg.kind === "signal-media-resync") {
      handleCommand("__resync");
    }
  });

  // ---- lifecycle -----------------------------------------------------------
  function onNav() {
    lastKey = "";
    scheduleNotify();
  }
  if (win && win.navigation &&
      typeof win.navigation.addEventListener === "function") {
    try {
      win.navigation.addEventListener("navigate", exportFunction(onNav, win));
    } catch (_) {}
  }

  window.addEventListener("pageshow", (e) => {
    documentActive = true;
    if (e.persisted) {
      lastKey = "";
      lastSent = null;
      reported = false;
      if (anyElementPlaying()) startTicker();
      scheduleNotify();
    }
  });
  window.addEventListener("pagehide", () => {
    documentActive = false;
    stopTicker();
    clearTimeout(notifyTimer);
    notifyTimer = null;
    if (reported) {
      browser.runtime.sendMessage({ kind: "remove", documentId }).catch(() => {});
    }
    reported = false;
    lastKey = "";
    lastSent = null;
  });

  scheduleNotify();
})();
