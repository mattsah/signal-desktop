/*
 * Signal Media Session Bridge — background script.
 * Consolidates media state from every tab/frame into one representative
 * track and forwards it to the native MPRIS host. Playback commands come
 * back from the host and are routed to the representative frame.
 */
"use strict";

const browser = globalThis.browser ?? chrome;
const HOST_NAME = "signal_de.media_bridge";
const VERSION = browser.runtime.getManifest().version;

let hostPort = null;
let reconnectTimer = null;
let reconnectDelayMs = 500;

const frames = new Map(); // "tabId:frameId" -> {key, tabId, frameId, windowId, track, seq, documentId}
let seqCounter = 0;
let repKey = null;
let repSig = null;
let lastSentKey = null;

const cleanString = (value, limit = 4096) =>
  typeof value === "string" ? value.slice(0, limit) : "";
const boundedNumber = (value, fallback, min, max) =>
  typeof value === "number" && Number.isFinite(value)
    ? Math.max(min, Math.min(max, value)) : fallback;

function normalizeTrack(t) {
  if (!t || typeof t !== "object") return null;
  let artUrl = cleanString(t.artUrl, 400 * 1024);
  if (!/^(https?:|data:image\/)/i.test(artUrl) ||
      artUrl.length > (/^data:/i.test(artUrl) ? 384 * 1024 : 8192)) {
    artUrl = "";
  }
  return {
    title: cleanString(t.title),
    artist: cleanString(t.artist),
    album: cleanString(t.album),
    pageUrl: cleanString(t.pageUrl, 8192),
    sourceId: cleanString(t.sourceId, 8192),
    artUrl,
    duration: boundedNumber(t.duration, 0, 0, 1e10),
    position: boundedNumber(t.position, 0, 0, 1e10),
    volume: boundedNumber(t.volume, 1, 0, 1),
    rate: boundedNumber(t.rate, 1, 0.25, 4),
    playing: t.playing === true,
    seeked: t.seeked === true,
    looping: t.looping === true,
    canSetVolume: t.canSetVolume === true,
    canSetRate: t.canSetRate === true,
    canSetLoop: t.canSetLoop === true,
    canSeek: t.canSeek === true,
    canGoNext: t.canGoNext === true,
    canGoPrevious: t.canGoPrevious === true,
  };
}

function pickRep() {
  let best = null;
  for (const f of frames.values()) {
    if (!best) { best = f; continue; }
    if (f.track.playing !== best.track.playing) {
      if (f.track.playing) best = f;
      continue;
    }
    if (f.seq > best.seq) best = f;
  }
  return best;
}

function send(msg) {
  if (!hostPort) return false;
  try {
    hostPort.postMessage(msg);
    return true;
  } catch {
    return false;
  }
}

function sync() {
  const rep = pickRep();
  if (!rep) {
    if (lastSentKey) {
      send({ type: "remove", key: lastSentKey });
      lastSentKey = null;
    }
    repKey = null;
    repSig = null;
    return;
  }
  const sig = JSON.stringify(rep.track);
  if (repKey === rep.key && repSig === sig) return;
  repKey = rep.key;
  repSig = sig;
  lastSentKey = rep.key;
  send({ type: "update", key: rep.key, track: rep.track });
}

function connectHost() {
  if (hostPort) return;
  let port;
  try {
    port = browser.runtime.connectNative(HOST_NAME);
  } catch {
    scheduleReconnect();
    return;
  }
  hostPort = port;
  const connectedAt = Date.now();
  port.onMessage.addListener((msg) => {
    if (!msg || typeof msg !== "object" || msg.type !== "command") return;
    const f = frames.get(msg.key);
    if (!f) return;
    if (msg.action === "raise") {
      browser.tabs.update(f.tabId, { active: true }).then((tab) => {
        if (tab && typeof tab.windowId === "number") {
          browser.windows.update(tab.windowId, { focused: true }).catch(() => {});
        }
      }).catch(() => {});
      return;
    }
    browser.tabs.sendMessage(f.tabId,
      { kind: "signal-media-command", action: msg.action, value: msg.value },
      { frameId: f.frameId }).catch(() => {});
  });
  port.onDisconnect.addListener(() => {
    void browser.runtime.lastError;
    if (hostPort !== port) return;
    hostPort = null;
    if (Date.now() - connectedAt >= 10000) reconnectDelayMs = 500;
    scheduleReconnect();
  });
  send({ type: "hello", version: VERSION });
  repKey = null;
  repSig = null;
  lastSentKey = null;
  sync();
  resyncTabs();
}

function resyncTabs() {
  browser.tabs.query({}).then((tabs) => {
    for (const t of tabs) {
      if (typeof t.id === "number") {
        browser.tabs.sendMessage(t.id, { kind: "signal-media-resync" }).catch(() => {});
      }
    }
  }).catch(() => {});
}

function scheduleReconnect() {
  if (reconnectTimer !== null) return;
  const delay = reconnectDelayMs;
  reconnectDelayMs = Math.min(reconnectDelayMs * 2, 5000);
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connectHost();
  }, delay);
}

function dropTab(tabId) {
  for (const [key, f] of frames) {
    if (f.tabId === tabId) frames.delete(key);
  }
  sync();
}

browser.runtime.onMessage.addListener((msg, sender) => {
  if (!sender.tab || !Number.isInteger(sender.tab.id) || sender.tab.id < 0) return;
  if (!msg || typeof msg !== "object") return;
  const tabId = sender.tab.id;
  const frameId = typeof sender.frameId === "number" ? sender.frameId : 0;
  const windowId = typeof sender.tab.windowId === "number" ? sender.tab.windowId : tabId;
  const key = `${tabId}:${frameId}`;
  const documentId = sender.documentId || msg.documentId || "";
  if (msg.kind === "update") {
    const track = normalizeTrack(msg.track);
    if (!track) return;
    frames.set(key, {
      key, tabId, frameId, windowId, track,
      seq: ++seqCounter, documentId,
    });
    sync();
  } else if (msg.kind === "remove") {
    const f = frames.get(key);
    if (f && (!f.documentId || !documentId || f.documentId === documentId)) {
      frames.delete(key);
      sync();
    }
  }
});

browser.tabs.onRemoved.addListener((tabId) => dropTab(tabId));
browser.tabs.onUpdated.addListener((tabId, changeInfo) => {
  if (changeInfo.status === "loading") dropTab(tabId);
});

connectHost();
