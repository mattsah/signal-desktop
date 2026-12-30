-- Persists PipeWire/PulseAudio sink volume and mute state across logins.
-- PipeWire/WirePlumber route restore can bring back an old percentage (e.g.
-- 41%) for a re-enumerated USB dock; Signal keeps its own last-known state
-- under ~/.config/signal-de/audio-state.json and reapplies it after login, then
-- follows all sink changes (media dropdown, hardware keys, pavucontrol).
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")
local Audio = require("signal.audio")

local M = {}

local STATE_FILE = S.CONFIG_HOME .. "/signal-de/audio-state.json"
local PID_FILE = S.CACHE .. "/ui/volume-daemon.pid"

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function proc_cmdline(pid)
  local raw = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return raw:gsub("%z", " ")
end

local function pid_alive(pid)
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  return proc_cmdline(pid):find("--volume-daemon", 1, true) ~= nil
end

local function proc_env(pid, key)
  local raw = U.read("/proc/" .. tostring(pid) .. "/environ") or ""
  return raw:match(key .. "=([^%z]*)") or ""
end

local function existing_daemon()
  local pid = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if pid and pid ~= own_pid() and pid_alive(pid) then return pid end
  return nil
end

local function read_state()
  local text = U.read(STATE_FILE)
  if not text or text == "" then return nil end
  local ok, obj = pcall(JSON.decode, text)
  if ok and type(obj) == "table" and type(obj.sinks) == "table" then
    return obj
  end
  return nil
end

local function query_sinks()
  local p = io.popen("LC_ALL=C pactl -f json list sinks 2>/dev/null", "r")
  if not p then return nil end
  local out = p:read("*a")
  p:close()
  if not out or out == "" then return nil end
  local ok, data = pcall(JSON.decode, out)
  if not ok or type(data) ~= "table" then return nil end
  local sinks = {}
  for _, sink in ipairs(data) do
    local name = sink.name
    if type(name) == "string" and name ~= "" and type(sink.volume) == "table" then
      local channel = sink.volume["front-left"] or sink.volume["mono"] or
        next(sink.volume)
      local value = channel and tonumber(channel.value)
      local vol = value and math.max(0, math.min(1, value / 65536)) or nil
      if vol then
        sinks[name] = {
          volume = vol, mute = sink.mute == true, state = sink.state,
        }
      end
    end
  end
  if next(sinks) == nil then return nil end
  return sinks
end

local last_saved = nil

local function save_state()
  local sinks = query_sinks()
  if not sinks then return false end
  local state = read_state() or { sinks = {} }
  state.sinks = state.sinks or {}
  local changed = false
  for name, info in pairs(sinks) do
    local prev = state.sinks[name]
    if not prev or math.abs((prev.volume or -1) - info.volume) > 0.0005 or
       (prev.mute == true) ~= (info.mute == true) then
      state.sinks[name] = {
        volume = math.floor(info.volume * 10000 + 0.5) / 10000,
        mute = info.mute,
      }
      changed = true
    end
  end
  if not changed then return true end
  state.updated = os.time()
  local encoded = JSON.encode(state)
  if encoded == last_saved then return true end
  U.mkdir(STATE_FILE:match("^(.*)/[^/]+$"))
  local tmp = STATE_FILE .. ".tmp." .. tostring(own_pid())
  local ok = U.write(tmp, encoded .. "\n")
  if not ok then return false end
  os.rename(tmp, STATE_FILE)
  last_saved = encoded
  return true
end

local function apply_saved(state)
  if not state or type(state.sinks) ~= "table" then return false end
  local present = query_sinks()
  if not present then return false end
  for name, saved in pairs(state.sinks) do
    if present[name] then
      local volume = tonumber(saved.volume)
      if volume then
        local raw = math.floor(math.max(0, math.min(1, volume)) * 65536 + 0.5)
        U.run("pactl set-sink-volume " .. U.shell_quote(name) .. " " ..
          tostring(raw) .. " 2>/dev/null", { log = "/dev/null" })
      end
      if saved.mute ~= nil then
        U.run("pactl set-sink-mute " .. U.shell_quote(name) .. " " ..
          (saved.mute and "1" or "0") .. " 2>/dev/null", { log = "/dev/null" })
      end
    end
  end
  return true
end

local function set_sink(name, volume, mute)
  local raw = math.floor(math.max(0, math.min(1, tonumber(volume) or 1)) * 65536 + 0.5)
  U.run("pactl set-sink-volume " .. U.shell_quote(name) .. " " .. tostring(raw) ..
    " 2>/dev/null", { log = "/dev/null" })
  U.run("pactl set-sink-mute " .. U.shell_quote(name) .. " " ..
    (mute and "1" or "0") .. " 2>/dev/null", { log = "/dev/null" })
end

local function apply_default_volume()
  local present = query_sinks()
  if not present then return false end
  for name in pairs(present) do
    set_sink(name, 1, false)
  end
  return true
end

local function default_sink_name()
  local p = io.popen("pactl get-default-sink 2>/dev/null", "r")
  if not p then return "" end
  local out = p:read("*a") or ""
  p:close()
  return (out:match("^%s*(.-)%s*$")) or ""
end

local function move_streams_to(name)
  local p = io.popen("pactl list short sink-inputs 2>/dev/null", "r")
  if not p then return end
  for line in p:lines() do
    local id = line:match("^(%d+)")
    if id then
      U.run("pactl move-sink-input " .. id .. " " .. U.shell_quote(name) .. " 2>/dev/null",
        { log = "/dev/null" })
    end
  end
  p:close()
end

-- Extra guard on top of PipeWire's module-switch-on-connect: when a Bluetooth
-- playback sink appears (headset connect or profile switch), make it default
-- and move active streams immediately even if nothing was playing yet.
local function switch_bluetooth_sink(name)
  if not tostring(name):match("^bluez_output%.") then return end
  if default_sink_name() == name then
    move_streams_to(name)
    return
  end
  local ok = U.run("pactl set-default-sink " .. U.shell_quote(name) .. " 2>/dev/null",
    { log = "/dev/null" })
  if ok then move_streams_to(name) end
end

-- Some headsets power down or drop the link when their A2DP sink remains
-- idle. Prime suspended sinks quickly and send a short silent keepalive pulse
-- periodically while connected so the headset stays awake and ready for audio.
local last_bt_prime = {}
local BT_KEEPALIVE_SECONDS = 20
local function keep_bluetooth_awake()
  local sinks = query_sinks()
  if not sinks then return end
  local now = os.time()
  for name, info in pairs(sinks) do
    if name:match("^bluez_output%.") then
      local last = last_bt_prime[name] or 0
      if info.state == "RUNNING" then
        last_bt_prime[name] = now
      elseif info.state == "SUSPENDED" then
        if now - last >= 3 then
          last_bt_prime[name] = now
          switch_bluetooth_sink(name)
          Audio.prime_sink(name)
        end
      elseif now - last >= BT_KEEPALIVE_SECONDS then
        last_bt_prime[name] = now
        switch_bluetooth_sink(name)
        Audio.prime_sink(name)
      end
    end
  end
end

local function changed_from(baseline, current)
  if not baseline or not current then return false end
  for name, info in pairs(current) do
    local prev = baseline[name]
    if prev then
      if math.abs((prev.volume or -1) - (info.volume or -1)) > 0.0005 or
         (prev.mute == true) ~= (info.mute == true) then
        return true
      end
    end
  end
  return false
end

local function wait_audio(seconds)
  local deadline = os.time() + (seconds or 20)
  repeat
    local sinks = query_sinks()
    if sinks and next(sinks) ~= nil then return true end
    os.execute("sleep 0.10")
  until os.time() >= deadline
  return false
end

-- Keep the Bluetooth auto-connect helper running even for existing sessions
-- whose copied ~/.config/niri/autostart.kdl predates its explicit entry.
local function ensure_bluetooth_autoconnect()
  local pid_file = S.CACHE .. "/ui/bluetooth-autoconnect.pid"
  local pid = tonumber((U.read(pid_file) or ""):match("^%s*(%d+)"))
  if pid then
    local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
    local st = stat and stat:match("^%d+ %(.*%) (%a)")
    if st and st ~= "Z" and
       proc_cmdline(pid):find("signal-de-bluetooth", 1, true) ~= nil then
      return
    end
  end
  local bin = S.ROOT .. "/bin/signal-de-bluetooth"
  if not U.exists(bin) then return end
  U.spawn_detached(U.shell_quote(bin) .. " --daemon")
end

local function session_socket()
  local sock = os.getenv("NIRI_SOCKET") or ""
  return sock ~= "" and sock or nil
end

local function session_alive(sock)
  if not sock then return true end
  local ok = os.execute("test -S " .. U.shell_quote(sock) .. " 2>/dev/null")
  return ok == true or ok == 0
end

function M.run()
  U.mkdir(S.CACHE .. "/ui")
  local my_sock = session_socket()
  local existing = existing_daemon()
  if existing then
    local old_sock = proc_env(existing, "NIRI_SOCKET")
    if my_sock and old_sock ~= my_sock then
      -- A daemon from a previous graphical session survived logout; replace
      -- it rather than letting it overwrite the saved state with the fresh
      -- WirePlumber defaults.
      os.execute("kill " .. tostring(existing) .. " >/dev/null 2>&1")
      for _ = 1, 25 do
        if not pid_alive(existing) then break end
        os.execute("sleep 0.05")
      end
      if pid_alive(existing) then
        os.execute("kill -9 " .. tostring(existing) .. " >/dev/null 2>&1")
      end
    else
      return
    end
  end
  U.write(PID_FILE, tostring(own_pid()) .. "\n")
  ensure_bluetooth_autoconnect()

  -- Until the user actually changes volume/mute, start every new session at
  -- 100% instead of persisting WirePlumber's restored route defaults. The
  -- first user modification then creates the saved per-sink state.
  local has_user_state = false
  local baseline = nil
  if wait_audio(20) then
    local saved = read_state()
    if saved and next(saved.sinks) ~= nil then
      has_user_state = true
      -- Let WirePlumber finish its own device-route restore, then override
      -- with Signal's persisted per-sink volume/mute.
      os.execute("sleep 0.9")
      apply_saved(saved)
      os.execute("sleep 0.35")
      apply_saved(saved)
      local present = query_sinks() or {}
      for name in pairs(present) do
        if not saved.sinks[name] then set_sink(name, 1, false) end
      end
      baseline = query_sinks()
    else
      os.execute("sleep 0.9")
      apply_default_volume()
      os.execute("sleep 0.35")
      apply_default_volume()
      os.execute("sleep 0.25")
      apply_default_volume()
      baseline = query_sinks()
    end
  end
  baseline = baseline or {}
  local known = {}
  for name in pairs(baseline) do
    known[name] = true
    if name:match("^bluez_output%.") then
      last_bt_prime[name] = os.time()
      switch_bluetooth_sink(name)
      Audio.prime_sink(name)
    end
  end

  local function handle_audio_event()
    os.execute("sleep 0.05")
    local current = query_sinks()
    if not current then return end
    local newly = {}
    for name in pairs(current) do
      if not known[name] then newly[#newly + 1] = name end
    end
    known = {}
    for name in pairs(current) do known[name] = true end
    if #newly > 0 then
      local saved = read_state()
      local saved_sinks = saved and saved.sinks or {}
      for _, name in ipairs(newly) do
        local is_bt = name:match("^bluez_output%.") ~= nil
        if is_bt then
          os.execute("sleep 0.25")
          switch_bluetooth_sink(name)
        end
        local info = saved_sinks[name]
        local volume, mute = 1, false
        if info then
          volume = tonumber(info.volume) or 1
          mute = info.mute == true
        end
        set_sink(name, volume, mute)
        if is_bt then
          last_bt_prime[name] = os.time()
          Audio.prime_sink(name)
        end
        baseline[name] = { volume = volume, mute = mute }
      end
      current = query_sinks() or current
    end
    if not has_user_state then
      local user_changed = changed_from(baseline, current)
      if user_changed then
        has_user_state = true
        baseline = current
        save_state()
      end
    else
      save_state()
    end
    keep_bluetooth_awake()
  end

  local sock = session_socket()
  while session_alive(sock) do
    -- pactl subscribe block-buffers when stdout is a pipe. stdbuf keeps events
    -- flowing so new sinks (Bluetooth headsets) and user volume changes are
    -- observed immediately. The short timeout bounds blocking so session exit
    -- and missed events during a restart are handled on the next pass.
    local p = io.popen("timeout 2 stdbuf -oL LC_ALL=C pactl subscribe 2>/dev/null", "r")
    if p then
      for line in p:lines() do
        if not session_alive(sock) then break end
        if line:find("sink", 1, true) or line:find("server", 1, true) then
          handle_audio_event()
        end
      end
      p:close()
    else
      os.execute("sleep 1")
    end
    if session_alive(sock) then handle_audio_event() end
  end
  local cur = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if cur == own_pid() then os.remove(PID_FILE) end
end

return M
