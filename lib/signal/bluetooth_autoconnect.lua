-- Keeps the last-used Bluetooth audio device connected when the headset is
-- powered on mid-session or the link drops. Uses WirePlumber's configured
-- default sink so it never tries to reconnect unrelated paired devices.
local S = require("signal")
local U = require("signal.util")
local B = require("signal.bluetooth")
local Audio = require("signal.audio")

local M = {}

local PID_FILE = S.CACHE .. "/ui/bluetooth-autoconnect.pid"
local LOG_FILE = S.LOGS .. "/bluetooth-autoconnect.log"
local STATE_FILE = S.HOME .. "/.local/state/wireplumber/default-nodes"

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function proc_cmdline(pid)
  local raw = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return raw:gsub("%z", " ")
end

local function pid_alive(pid)
  pid = tonumber(pid)
  if not pid then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = proc_cmdline(pid)
  return cmd:find("signal-de-bluetooth", 1, true) ~= nil and
    cmd:find("--daemon", 1, true) ~= nil
end

local function proc_env(pid, key)
  local raw = U.read("/proc/" .. tostring(pid) .. "/environ") or ""
  return raw:match(key .. "=([^%z]*)") or ""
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

local function log_line(text)
  U.mkdir(S.LOGS)
  local f = io.open(LOG_FILE, "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(text) .. "\n")
    f:close()
  end
end

local function configured_audio_address()
  local text = U.read(STATE_FILE) or ""
  local value = text:match("[\r\n]default%.configured%.audio%.sink=([^\r\n]+)")
    or text:match("^default%.configured%.audio%.sink=([^\r\n]+)")
  if not value or not value:match("^bluez_output%.") then return nil end
  local mac = value:match("^bluez_output%.([%x_]+)")
  if not mac then return nil end
  mac = mac:gsub("_", ":"):upper()
  if not mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then return nil end
  return mac
end

local function stale_audio_sink(addr)
  if not addr or addr == "" then return nil end
  local prefix = "bluez_output." .. tostring(addr):upper():gsub(":", "_") .. "."
  for _, s in ipairs(Audio.sinks()) do
    if s.sink_name and s.sink_name:sub(1, #prefix) == prefix then
      return s.sink_name
    end
  end
  return nil
end

function M.run()
  U.mkdir(S.CACHE .. "/ui")
  local my_sock = session_socket()
  local existing = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if existing and existing ~= own_pid() and pid_alive(existing) then
    local old_sock = proc_env(existing, "NIRI_SOCKET")
    if my_sock and old_sock ~= my_sock then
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

  local failures = 0
  local next_check = 0
  local was_connected = false
  local audio_missing = 0
  local sock = session_socket()
  local delays = { 3, 10, 30 }
  while session_alive(sock) do
    local now = os.time()
    if now >= next_check then
      local st = B.status()
      if not st.powered then
        was_connected = false
        audio_missing = 0
        next_check = now + 10
      else
        local addr = configured_audio_address()
        if not addr or not B.available() then
          next_check = now + 10
        elseif B.connected(addr) then
          failures = 0
          was_connected = true
          B.clear_autoconnect_skip(addr)
          local ok_audio = Audio.ensure_bluetooth_audio(addr)
          if ok_audio then
            audio_missing = 0
            next_check = os.time() + 3
          else
            audio_missing = audio_missing + 1
            log_line("Connected but audio output not ready (" ..
              tostring(audio_missing) .. ")")
            if audio_missing >= 3 then
              log_line("Resetting Bluetooth connection to recover audio")
              B.reset_connection(addr)
              was_connected = false
              audio_missing = 0
              next_check = os.time() + 2
            else
              next_check = os.time() + 2
            end
          end
        elseif B.autoconnect_skipped(addr) then
          was_connected = false
          audio_missing = 0
          next_check = now + 30
        else
          if was_connected then
            log_line("Connection lost; reconnecting")
          end
          was_connected = false
          local stale = stale_audio_sink(addr)
          if stale then
            -- BlueZ says disconnected while WirePlumber still exposes the old
            -- card/sink (and may leave Connect() busy/hung). Disconnect clears
            -- both the stale BlueZ service state and the audio node.
            log_line("Clearing stale audio state")
            B.reset_connection(addr)
            os.execute("sleep 0.4")
          end
          log_line("Connecting to " .. addr)
          local ok, err = B.connect(addr, { log = log_line, auto = true })
          if ok then
            failures = 0
            was_connected = true
            local ok_audio, sink = Audio.ensure_bluetooth_audio(addr, { prime = true })
            log_line("Connected to " .. addr)
            if ok_audio then
              log_line("Audio output ready: " .. tostring(sink))
              audio_missing = 0
              next_check = os.time() + 3
            else
              log_line("Audio output not ready yet")
              audio_missing = 1
              next_check = os.time() + 2
            end
          else
            was_connected = false
            failures = failures + 1
            local delay = delays[math.min(failures, #delays)]
            next_check = os.time() + delay
            log_line("Connect failed: " .. tostring(err) ..
              " · retrying in " .. tostring(delay) .. "s")
          end
        end
      end
    end
    os.execute("sleep 1")
  end
  local cur = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if cur == own_pid() then os.remove(PID_FILE) end
end

return M
