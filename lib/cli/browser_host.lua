-- Signal browser media bridge native-messaging host.
-- Receives Media Session / media element state from the Firefox bridge
-- extension over native messaging and exposes it as an MPRIS player so
-- playerctl, media keys and Signal's media dropdown work with web players
-- (including Web Audio sites Firefox's built-in MPRIS ignores).
local lgi = require("lgi")
local GLib = lgi.require("GLib", "2.0")
local Gio = lgi.require("Gio", "2.0")
local GObject = lgi.require("GObject", "2.0")
local Closure = GObject.Closure

local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")

local M = {}

local MPRIS_XML = [[
<node>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="DesktopEntry" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg name="Offset" type="x" direction="in"/></method>
    <method name="SetPosition"><arg name="TrackId" type="o" direction="in"/><arg name="Position" type="x" direction="in"/></method>
    <method name="OpenUri"><arg name="Uri" type="s" direction="in"/></method>
    <signal name="Seeked"><arg name="Position" type="x"/></signal>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="LoopStatus" type="s" access="readwrite"/>
    <property name="Rate" type="d" access="readwrite"/>
    <property name="Shuffle" type="b" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>
]]

local B64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_MAP = {}
for i = 1, #B64_ALPHABET do
  B64_MAP[B64_ALPHABET:sub(i, i)] = i - 1
end

local function b64decode(data)
  data = data:gsub("%s+", "")
  local out, n, i = {}, 0, 1
  while i <= #data do
    local c1, c2, c3, c4 = data:sub(i, i), data:sub(i + 1, i + 1),
      data:sub(i + 2, i + 2), data:sub(i + 3, i + 3)
    local a = B64_MAP[c1]
    local b = B64_MAP[c2]
    if not a or not b then break end
    local c = c3 ~= "=" and B64_MAP[c3] or 0
    local d = c4 ~= "=" and B64_MAP[c4] or 0
    local v = (a << 18) | (b << 12) | (c << 6) | d
    n = n + 1
    out[n] = string.char((v >> 16) & 0xff)
    if c3 ~= "=" then
      n = n + 1
      out[n] = string.char((v >> 8) & 0xff)
    end
    if c4 ~= "=" then
      n = n + 1
      out[n] = string.char(v & 0xff)
    end
    i = i + 4
  end
  return table.concat(out)
end

local function fnv1a32(s)
  local h = 2166136261
  for i = 1, #s do
    h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
  end
  return string.format("%08x", h)
end

local trim = U.trim

local function clean_string(v, limit)
  if type(v) ~= "string" then return "" end
  if #v > limit then return "" end
  return v
end

local function clean_number(v, fallback, min, max)
  if type(v) ~= "number" or v ~= v then return fallback end
  if v == math.huge then return fallback end
  if v == -math.huge then return fallback end
  if min and v < min then v = min end
  if max and v > max then v = max end
  return v
end

local function normalize_track(raw)
  if type(raw) ~= "table" then return nil end
  local track = {
    title = clean_string(raw.title, 4096),
    artist = clean_string(raw.artist, 4096),
    album = clean_string(raw.album, 4096),
    artUrl = clean_string(raw.artUrl, 512 * 1024),
    pageUrl = clean_string(raw.pageUrl, 8192),
    sourceId = clean_string(raw.sourceId, 8192),
    duration = clean_number(raw.duration, 0, 0, 1e10),
    position = clean_number(raw.position, 0, 0, 1e10),
    volume = clean_number(raw.volume, 1, 0, 1),
    rate = clean_number(raw.rate, 1, 0.25, 4),
    playing = raw.playing == true,
    seeked = raw.seeked == true,
    looping = raw.looping == true,
    canSetVolume = raw.canSetVolume == true,
    canSetRate = raw.canSetRate == true,
    canSetLoop = raw.canSetLoop == true,
    canSeek = raw.canSeek == true,
    canGoNext = raw.canGoNext == true,
    canGoPrevious = raw.canGoPrevious == true,
  }
  if track.artUrl ~= "" then
    if track.artUrl:sub(1, 5) == "data:" then
      if #track.artUrl > 512 * 1024 then track.artUrl = "" end
    elseif not track.artUrl:match("^https?://") then
      track.artUrl = ""
    end
  end
  return track
end

local function percent_encode_path(path)
  return (path:gsub("[^%w/%-%._~]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

local function artwork_uri(track)
  local art = track and track.artUrl or ""
  if art == "" then return nil end
  if art:match("^https?://") then return art end
  local mime, b64 = art:match("^data:([^;,]+);base64,(.*)$")
  if not mime or not b64 then return nil end
  local mime_lower = mime:lower()
  if mime_lower ~= "image/jpeg" and mime_lower ~= "image/jpg" and
     mime_lower ~= "image/png" and mime_lower ~= "image/webp" and
     mime_lower ~= "image/gif" then
    return nil
  end
  local ok, data = pcall(b64decode, b64)
  if not ok or not data or #data == 0 or #data > 512 * 1024 then return nil end
  local ext = mime_lower == "image/png" and "png"
    or (mime_lower == "image/webp" and "webp"
      or (mime_lower == "image/gif" and "gif" or "jpg"))
  local dir = S.CACHE .. "/media-art"
  U.mkdir(dir)
  local path = dir .. "/" .. fnv1a32(mime_lower .. ":" .. data) .. "." .. ext
  if not U.exists(path) then
    local f = io.open(path, "wb")
    if f then
      f:write(data)
      f:close()
    end
  end
  if not U.exists(path) then return nil end
  return "file://" .. percent_encode_path(path)
end

-- Per-process player state -------------------------------------------------
local state = {
  players = {},
  seq = 0,
  current_key = nil,
  current_track = nil,
  current_trackid = "/org/signal_de/firefox/track/0",
  current_identity = nil,
  track_counter = 0,
  status = "Stopped",
  base_pos_us = 0,
  base_mono = GLib.get_monotonic_time(),
  art_uri = nil,
  connections = {},
  closed = false,
}

local MAIN_LOOP = nil
local CONN = nil
local OWNER_ID = nil
local KEEPALIVE = {}
local STDIN = nil
local STDIN_CHANNEL = nil
local IFACE_ROOT = nil
local IFACE_PLAYER = nil
local LOG_PATH = S.LOGS .. "/browser-media-host.log"
local PID = tonumber((U.read("/proc/self/stat") or ""):match("^(%d+)")) or 0

local function log(line)
  local f = io.open(LOG_PATH, "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(line) .. "\n")
    f:close()
  end
end

local function write_native(obj)
  local ok, body = pcall(JSON.encode, obj)
  if not ok then
    log("json encode failed: " .. tostring(body))
    return false
  end
  local frame = string.pack("<I4", #body) .. body
  local okw, err = pcall(function()
    io.stdout:setvbuf("no")
    io.stdout:write(frame)
    io.stdout:flush()
  end)
  if not okw then log("native write failed: " .. tostring(err)) end
  return okw
end

local function send_command(action, value)
  if not state.current_key then return end
  local msg = { type = "command", key = state.current_key, action = action }
  if value ~= nil then msg.value = value end
  write_native(msg)
end

local function current_position_us()
  local track = state.current_track
  if not track then return 0 end
  local pos = state.base_pos_us
  if state.status == "Playing" then
    local elapsed = GLib.get_monotonic_time() - state.base_mono
    pos = pos + math.floor(elapsed * (track.rate or 1))
  end
  local dur = math.floor((track.duration or 0) * 1e6)
  if dur > 0 then
    if pos < 0 then pos = 0 end
    if pos > dur then pos = dur end
  elseif pos < 0 then
    pos = 0
  end
  return pos
end

local function current_metadata_variants()
  local track = state.current_track
  local meta = {
    ["mpris:trackid"] = GLib.Variant("o", state.current_trackid),
  }
  if not track then return meta end
  if track.title ~= "" then meta["xesam:title"] = GLib.Variant("s", track.title) end
  if track.artist ~= "" then
    local artists = {}
    for part in (track.artist .. "\n"):gmatch("(.-)\n") do
      if part ~= "" then artists[#artists + 1] = part end
    end
    meta["xesam:artist"] = GLib.Variant("as", artists)
  else
    meta["xesam:artist"] = GLib.Variant("as", {})
  end
  if track.album ~= "" then meta["xesam:album"] = GLib.Variant("s", track.album) end
  if track.pageUrl ~= "" then meta["xesam:url"] = GLib.Variant("s", track.pageUrl) end
  if state.art_uri then meta["mpris:artUrl"] = GLib.Variant("s", state.art_uri) end
  if track.duration > 0 then
    meta["mpris:length"] = GLib.Variant("x", math.floor(track.duration * 1e6))
  end
  return meta
end

local function metadata_fingerprint()
  local track = state.current_track
  if not track then return "none" end
  return table.concat({
    state.current_trackid, track.title, track.artist, track.album,
    track.pageUrl, state.art_uri or "", tostring(track.duration),
  }, "\0")
end

local function root_prop(name)
  if name == "CanQuit" then return GLib.Variant("b", false)
  elseif name == "CanRaise" then return GLib.Variant("b", true)
  elseif name == "HasTrackList" then return GLib.Variant("b", false)
  elseif name == "Identity" then return GLib.Variant("s", "Firefox")
  elseif name == "DesktopEntry" then return GLib.Variant("s", "firefox-esr")
  elseif name == "SupportedUriSchemes" then return GLib.Variant("as", {})
  elseif name == "SupportedMimeTypes" then return GLib.Variant("as", {})
  end
  return nil
end

local function player_prop(name)
  local track = state.current_track
  local playing = state.status == "Playing"
  if name == "PlaybackStatus" then return GLib.Variant("s", state.status)
  elseif name == "LoopStatus" then
    return GLib.Variant("s", track and track.looping and "Track" or "None")
  elseif name == "Rate" then
    return GLib.Variant("d", track and track.rate or 1.0)
  elseif name == "Shuffle" then return GLib.Variant("b", false)
  elseif name == "Metadata" then
    return GLib.Variant("a{sv}", current_metadata_variants())
  elseif name == "Volume" then
    return GLib.Variant("d", track and track.volume or 1.0)
  elseif name == "Position" then
    return GLib.Variant("x", current_position_us())
  elseif name == "MinimumRate" then return GLib.Variant("d", 0.25)
  elseif name == "MaximumRate" then return GLib.Variant("d", 4.0)
  elseif name == "CanGoNext" then
    return GLib.Variant("b", track and track.canGoNext == true or false)
  elseif name == "CanGoPrevious" then
    return GLib.Variant("b", track and track.canGoPrevious == true or false)
  elseif name == "CanPlay" then return GLib.Variant("b", track ~= nil)
  elseif name == "CanPause" then return GLib.Variant("b", track ~= nil)
  elseif name == "CanSeek" then
    return GLib.Variant("b", track and track.canSeek == true or false)
  elseif name == "CanControl" then return GLib.Variant("b", true)
  end
  return nil
end

local function emit_changed(changed)
  if not CONN then return end
  local any = false
  for _ in pairs(changed) do any = true; break end
  if not any then return end
  pcall(function()
    CONN:emit_signal(
      "org.freedesktop.DBus.Properties",
      "/org/mpris/MediaPlayer2",
      "org.freedesktop.DBus.Properties",
      "PropertiesChanged",
      GLib.Variant("(sa{sv}as)",
        { "org.mpris.MediaPlayer2.Player", changed, {} }))
  end)
end

local function acquire_name()
  if OWNER_ID then return end
  if not CONN or not MAIN_LOOP then return end
  local acquired = Closure(function()
    log("MPRIS name acquired")
  end)
  local lost = Closure(function()
    if state.closed then return end
    log("MPRIS name lost")
    OWNER_ID = nil
  end)
  KEEPALIVE[#KEEPALIVE + 1] = { acquired, lost }
  local name = "org.mpris.MediaPlayer2.firefox.signal-de" .. tostring(PID)
  OWNER_ID = Gio.bus_own_name(Gio.BusType.SESSION, name,
    Gio.BusNameOwnerFlags.NONE, acquired, nil, lost)
  log("owning MPRIS name " .. name)
end

local function release_name_if_idle()
  if next(state.players) == nil and OWNER_ID then
    pcall(function() Gio.bus_unown_name(OWNER_ID) end)
    OWNER_ID = nil
    log("released MPRIS name")
  end
end

local function pick_rep()
  local best_key, best
  for key, entry in pairs(state.players) do
    if not best or (entry.track.playing and not best.track.playing) or
       (entry.track.playing == best.track.playing and entry.seq > best.seq) then
      best_key, best = key, entry
    end
  end
  return best_key, best
end

local function refresh_state()
  local key, entry = pick_rep()
  local old_status = state.status
  local old_meta = metadata_fingerprint()
  local old_volume = state.current_track and state.current_track.volume or 1
  local old_rate = state.current_track and state.current_track.rate or 1
  local old_loop = state.current_track and state.current_track.looping or false
  local old_caps = state.current_track and table.concat({
    tostring(state.current_track.canGoNext), tostring(state.current_track.canGoPrevious),
    tostring(state.current_track.canSeek), tostring(state.current_track.canPlay),
    tostring(state.current_track.canPause),
  }, ",") or ""

  if entry then
    local track = entry.track
    state.current_key = key
    state.current_track = track
    state.status = track.playing and "Playing" or "Paused"
    state.base_pos_us = math.floor((track.position or 0) * 1e6)
    state.base_mono = GLib.get_monotonic_time()
    state.art_uri = artwork_uri(track)
    local identity = table.concat({
      track.title, track.artist, track.album, track.pageUrl,
      track.sourceId, tostring(track.duration), track.artUrl,
    }, "\0")
    if identity ~= state.current_identity then
      state.current_identity = identity
      state.track_counter = state.track_counter + 1
      state.current_trackid = "/org/signal_de/firefox/track/" .. state.track_counter
    end
    acquire_name()
  else
    state.current_key = nil
    state.current_track = nil
    state.status = "Stopped"
    state.base_pos_us = 0
    state.base_mono = GLib.get_monotonic_time()
    state.art_uri = nil
    state.current_identity = nil
  end

  local changed = {}
  if state.status ~= old_status then
    changed.PlaybackStatus = GLib.Variant("s", state.status)
  end
  if metadata_fingerprint() ~= old_meta then
    changed.Metadata = GLib.Variant("a{sv}", current_metadata_variants())
  end
  local new_volume = state.current_track and state.current_track.volume or 1
  local new_rate = state.current_track and state.current_track.rate or 1
  local new_loop = state.current_track and state.current_track.looping or false
  local new_caps = state.current_track and table.concat({
    tostring(state.current_track.canGoNext), tostring(state.current_track.canGoPrevious),
    tostring(state.current_track.canSeek), tostring(state.current_track.canPlay),
    tostring(state.current_track.canPause),
  }, ",") or ""
  if new_volume ~= old_volume then changed.Volume = GLib.Variant("d", new_volume) end
  if new_rate ~= old_rate then changed.Rate = GLib.Variant("d", new_rate) end
  if new_loop ~= old_loop then
    changed.LoopStatus = GLib.Variant("s", new_loop and "Track" or "None")
  end
  if new_caps ~= old_caps then
    changed.CanGoNext = GLib.Variant("b", state.current_track and state.current_track.canGoNext == true or false)
    changed.CanGoPrevious = GLib.Variant("b", state.current_track and state.current_track.canGoPrevious == true or false)
    changed.CanSeek = GLib.Variant("b", state.current_track and state.current_track.canSeek == true or false)
    changed.CanPlay = GLib.Variant("b", state.current_track ~= nil)
    changed.CanPause = GLib.Variant("b", state.current_track ~= nil)
  end
  emit_changed(changed)
  release_name_if_idle()
end

local function on_method(conn, sender, path, iface, method, params, invocation)
  local ok, err = pcall(function()
    if iface == "org.mpris.MediaPlayer2" then
      if method == "Raise" then send_command("raise")
      elseif method == "Quit" then -- no-op; closing Firefox is not MPRIS's job
      end
    elseif iface == "org.mpris.MediaPlayer2.Player" then
      if method == "Play" then send_command("play")
      elseif method == "Pause" then send_command("pause")
      elseif method == "PlayPause" then send_command("playpause")
      elseif method == "Stop" then send_command("stop")
      elseif method == "Next" then send_command("next")
      elseif method == "Previous" then send_command("previous")
      elseif method == "Seek" then
        local offset_us = tonumber(params[1]) or 0
        send_command("seek", offset_us / 1e6)
      elseif method == "SetPosition" then
        local trackid = tostring(params[1] or "")
        local pos_us = tonumber(params[2]) or 0
        if trackid == state.current_trackid then
          send_command("setposition", pos_us / 1e6)
        end
      elseif method == "OpenUri" then
        -- Ignore external URIs; live tabs are managed by the extension.
      end
    end
  end)
  if not ok then log("method failed: " .. tostring(err)) end
  invocation:return_value(nil)
end

local function on_get(conn, sender, path, iface, name)
  local prop
  if iface == "org.mpris.MediaPlayer2" then
    prop = root_prop(name)
  elseif iface == "org.mpris.MediaPlayer2.Player" then
    prop = player_prop(name)
  end
  if not prop then error("unknown property " .. tostring(iface) .. "." .. tostring(name)) end
  return prop
end

local function on_set(conn, sender, path, iface, name, value)
  if iface == "org.mpris.MediaPlayer2.Player" then
    if name == "Volume" then
      pcall(function() send_command("setvolume", value:get_double()) end)
      return true
    elseif name == "Rate" then
      pcall(function() send_command("setrate", value:get_double()) end)
      return true
    elseif name == "LoopStatus" then
      pcall(function()
        local s = value:get_string()
        send_command("setloop", s == "Track" and 1 or 0)
      end)
      return true
    end
  end
  return false
end

local function handle_message(raw)
  local ok, msg = pcall(JSON.decode, raw)
  if not ok or type(msg) ~= "table" then
    log("invalid native message: " .. tostring(msg))
    return
  end
  local kind = msg.type
  if kind == "hello" then
    log("hello version=" .. tostring(msg.version))
  elseif kind == "update" then
    local key = tostring(msg.key or "")
    local track = normalize_track(msg.track)
    if key ~= "" and track then
      state.seq = state.seq + 1
      state.players[key] = { track = track, seq = state.seq }
      refresh_state()
    end
  elseif kind == "remove" then
    local key = tostring(msg.key or "")
    if key ~= "" and state.players[key] then
      state.players[key] = nil
      refresh_state()
    elseif next(state.players) == nil then
      refresh_state()
    end
  end
end

local function read_exact(fd, n)
  local chunks, got = {}, 0
  while got < n do
    local ok, bytes = pcall(function() return fd:read_bytes(n - got, nil) end)
    if not ok or not bytes then return nil end
    local size = bytes:get_size()
    if size <= 0 then return nil end
    local data = bytes:get_data()
    chunks[#chunks + 1] = data
    got = got + #data
  end
  return table.concat(chunks)
end

local function on_stdin(channel, condition)
  if state.closed then return false end
  local hdr = read_exact(STDIN, 4)
  if not hdr then
    state.closed = true
    if MAIN_LOOP then MAIN_LOOP:quit() end
    return false
  end
  local len = string.unpack("<I4", hdr)
  if len <= 0 or len > 4 * 1024 * 1024 then
    log("invalid native message length " .. tostring(len))
    return true
  end
  local body = read_exact(STDIN, len)
  if not body then
    state.closed = true
    if MAIN_LOOP then MAIN_LOOP:quit() end
    return false
  end
  local ok, err = pcall(handle_message, body)
  if not ok then log("message handler error: " .. tostring(err)) end
  return true
end

local function write_pidfile()
  local dir = S.CACHE .. "/ui"
  U.mkdir(dir)
  -- Not an exclusive Signal GUI: intentionally uses a separate name so it
  -- does not close Settings/Media when Firefox starts.
  local pid = (U.read("/proc/self/stat") or ""):match("^(%d+)")
  if pid then U.write(dir .. "/browser-media-host.pid", pid .. "\n") end
end

function M.main(args)
  local node = Gio.DBusNodeInfo.new_for_xml(MPRIS_XML)
  IFACE_ROOT = node.interfaces[1]
  IFACE_PLAYER = node.interfaces[2]
  CONN = Gio.bus_get_sync(Gio.BusType.SESSION, nil)
  if not CONN then
    log("no session bus")
    os.exit(1)
  end

  local method_cb = Closure(on_method)
  local get_cb = Closure(on_get)
  local set_cb = Closure(on_set)
  KEEPALIVE[#KEEPALIVE + 1] = { method_cb, get_cb, set_cb }
  CONN:register_object("/org/mpris/MediaPlayer2", IFACE_ROOT, method_cb, get_cb, set_cb)
  CONN:register_object("/org/mpris/MediaPlayer2", IFACE_PLAYER, method_cb, get_cb, set_cb)

  STDIN = Gio.UnixInputStream.new(0, false)
  MAIN_LOOP = GLib.MainLoop.new(nil, false)
  write_pidfile()
  STDIN_CHANNEL = GLib.IOChannel.unix_new(0)
  STDIN_CHANNEL:set_encoding(nil)
  STDIN_CHANNEL:set_buffered(false)
  KEEPALIVE[#KEEPALIVE + 1] = STDIN_CHANNEL
  GLib.io_add_watch(STDIN_CHANNEL, GLib.PRIORITY_DEFAULT,
    GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
    on_stdin)
  log("started")
  MAIN_LOOP:run()
  state.closed = true
  log("exiting")
end

return M
