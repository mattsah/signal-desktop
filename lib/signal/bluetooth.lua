-- BlueZ (bluetoothctl) backend for Signal's floating Bluetooth dropdown.
local S = require("signal")
local U = require("signal.util")

local M = {}

local trim = U.trim

local function run(cmd)
  local ok, code, out = U.run("LC_ALL=C timeout " .. cmd .. " 2>/dev/null",
    { log = "/dev/null" })
  return ok, U.strip_ansi(out or ""), code
end

local function clean_lines(text)
  local lines = {}
  for line in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
    line = trim(U.strip_ansi(line))
    if line ~= "" then lines[#lines + 1] = line end
  end
  return lines
end

local function clean_error(text)
  local lines = clean_lines(text)
  for i = #lines, 1, -1 do
    local l = lines[i]
      :gsub("^Failed%s+to%s+[%w%s]-:%s*", "")
      :gsub("^Failed:%s*", "")
      :gsub("^Failed%s*", "")
    if l ~= "" and not l:match("^%[") and not l:match("^Device ") and
       not l:match("^Changing ") and not l:match("^Attempting ") and
       not l:match("^Controller ") then
      if l:match("br%-connection%-page%-timeout") then
        l = "device not reachable (page timeout)"
      elseif l:match("br%-connection%-busy") or l:match("InProgress") then
        l = "connection already in progress"
      else
        l = l:gsub("^org%.bluez%.Error%.[%w]+%s*", "")
      end
      return U.truncate(l, 64)
    end
  end
  return "BlueZ request failed"
end

local function is_mac_name(name)
  return name ~= nil and (
    name:match("^%x%x%-%x%x%-%x%x%-%x%x%-%x%x%-%x%x$") ~= nil or
    name:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") ~= nil
  )
end

function M.available()
  return U.which("bluetoothctl") ~= nil
end

local function action_succeeded(out)
  local lower = tostring(out or ""):lower()
  return not (lower:match("failed") or lower:match("not available") or
    lower:match("does not exist") or lower:match("error"))
end

local function read_pipe(p)
  if not p then return "" end
  local out = p:read("*a") or ""
  p:close()
  return out
end

local function parse_filtered_output(out)
  local set = {}
  for _, line in ipairs(clean_lines(out)) do
    local addr = line:match("^Device%s+([%x:]+)%s+")
    if addr then set[addr] = true end
  end
  return set
end

local function parse_info_output(out)
  local info = {}
  for _, line in ipairs(clean_lines(out)) do
    local k, v = line:match("^([%w%s]+):%s*(.-)$")
    if k then info[k:lower()] = v end
  end
  return info
end

local function parse_status_outputs(show_out, connected_out)
  local st = {
    available = true,
    controller = false,
    powered = false,
    discovering = false,
    alias = "",
    address = "",
    connected_count = 0,
    connected_name = "",
  }
  for _, line in ipairs(clean_lines(show_out)) do
    local addr = line:match("^Controller%s+([%x:]+)%s+%(")
    if addr then
      st.controller = true
      st.address = addr
    else
      local k, v = line:match("^([%w]+):%s*(.-)$")
      if k == "Powered" then st.powered = (v == "yes")
      elseif k == "Discovering" then st.discovering = (v == "yes")
      elseif k == "Alias" and v ~= "" then st.alias = v
      elseif k == "Name" and st.alias == "" and v ~= "" then st.alias = v end
    end
  end
  if st.powered then
    for _, line in ipairs(clean_lines(connected_out)) do
      local addr, name = line:match("^Device%s+([%x:]+)%s+(.+)$")
      if addr then
        st.connected_count = st.connected_count + 1
        if st.connected_name == "" then st.connected_name = trim(name) end
      end
    end
  end
  return st
end

local function parse_battery(info)
  local raw = trim(info["battery percentage"] or "")
  if raw == "" then return "" end
  local pct = raw:match("^0x%x+%s*%((%d+)%)")
  if pct then return pct .. "%" end
  pct = raw:match("^(%d+)%%?$")
  if pct then return pct .. "%" end
  return raw
end

-- Exposed for parser regression tests against captured bluetoothctl output.
M.parse_status_outputs = parse_status_outputs
M.parse_filtered_output = parse_filtered_output
M.parse_info_output = parse_info_output
M.parse_battery = parse_battery
M.clean_error = clean_error

function M.status()
  local st = {
    available = M.available(),
    controller = false,
    powered = false,
    discovering = false,
    alias = "",
    address = "",
    connected_count = 0,
    connected_name = "",
  }
  if not st.available then return st end
  local p_show = io.popen("LC_ALL=C timeout 3 bluetoothctl show 2>/dev/null", "r")
  local p_conn = io.popen("LC_ALL=C timeout 3 bluetoothctl devices Connected 2>/dev/null", "r")
  local show_out = read_pipe(p_show)
  local conn_out = read_pipe(p_conn)
  return parse_status_outputs(show_out, conn_out)
end

local function empty_status()
  return {
    available = false,
    controller = false,
    powered = false,
    discovering = false,
    alias = "",
    address = "",
    connected_count = 0,
    connected_name = "",
  }
end

-- Start the BlueZ queries before the GTK GUI loads, then finish parsing after
-- lua-lgi/GTK import so the dropdown paints populated immediately.
function M.devices_begin()
  local st = empty_status()
  st.available = M.available()
  if not st.available then return { available = false, status = st } end
  local p_show = io.popen("LC_ALL=C timeout 3 bluetoothctl show 2>/dev/null", "r")
  local p_paired = io.popen("LC_ALL=C timeout 3 bluetoothctl devices Paired 2>/dev/null", "r")
  local p_conn = io.popen("LC_ALL=C timeout 3 bluetoothctl devices Connected 2>/dev/null", "r")
  local p_devices = io.popen("LC_ALL=C timeout 3 bluetoothctl devices 2>/dev/null", "r")
  local show_out = read_pipe(p_show)
  local paired_out = read_pipe(p_paired)
  local conn_out = read_pipe(p_conn)
  local devices_out = read_pipe(p_devices)
  st = parse_status_outputs(show_out, conn_out)
  local pref = { available = true, status = st }
  if not st.available or not st.controller or not st.powered then return pref end
  local paired_set = parse_filtered_output(paired_out)
  local connected_set = parse_filtered_output(conn_out)
  local candidates = {}
  local info_handles = {}
  for _, line in ipairs(clean_lines(devices_out)) do
    local addr, line_name = line:match("^Device%s+([%x:]+)%s+(.+)$")
    if addr then
      local connected = connected_set[addr] == true
      local paired = paired_set[addr] == true
      local initial_name = trim(line_name)
      local needs_info = paired or connected or not is_mac_name(initial_name)
      candidates[#candidates + 1] = {
        addr = addr, line_name = line_name, paired = paired,
        connected = connected, needs_info = needs_info,
      }
      if needs_info then
        info_handles[#info_handles + 1] = io.popen(
          "LC_ALL=C timeout 3 bluetoothctl info " ..
          U.shell_quote(addr) .. " 2>/dev/null", "r")
      end
    end
  end
  pref.candidates = candidates
  pref.info_handles = info_handles
  return pref
end

function M.devices_close(prefetch)
  if not prefetch or not prefetch.info_handles then return end
  for _, p in ipairs(prefetch.info_handles) do
    if p then p:close() end
  end
  prefetch.info_handles = {}
end

function M.devices_finish(prefetch)
  local st = prefetch and prefetch.status or empty_status()
  if not prefetch or not prefetch.available or not st.controller or not st.powered then
    return {}, st
  end
  local candidates = prefetch.candidates or {}
  local info_handles = prefetch.info_handles or {}
  prefetch.info_handles = {}
  local ih = 1
  local list = {}
  for _, cand in ipairs(candidates) do
    local info = {}
    if cand.needs_info then
      info = parse_info_output(read_pipe(info_handles[ih]))
      ih = ih + 1
    end
    local connected = cand.connected
    local paired = cand.paired
    local name = trim(info.alias or info.name or cand.line_name)
    local blocked = info.blocked == "yes"
    local trusted = info.trusted == "yes"
    if paired or connected or blocked or trusted or not is_mac_name(name) then
      list[#list + 1] = {
        address = cand.addr,
        name = name ~= "" and name or cand.addr,
        alias = trim(info.alias or name),
        icon = trim(info.icon or ""),
        class = trim(info.class or ""),
        battery = parse_battery(info),
        paired = paired or info.paired == "yes",
        bonded = info.bonded == "yes",
        trusted = trusted,
        connected = connected or info.connected == "yes",
        blocked = blocked,
      }
    end
  end
  table.sort(list, function(a, b)
    if a.blocked ~= b.blocked then return not a.blocked end
    if a.connected ~= b.connected then return a.connected end
    if a.paired ~= b.paired then return a.paired end
    if a.trusted ~= b.trusted then return a.trusted end
    return a.name:lower() < b.name:lower()
  end)
  return list, st
end

-- Known/paired and currently discovered devices, sorted connected/paired first.
-- BlueZ queries (and per-device info lookups) run concurrently.
function M.devices()
  local prefetch = M.devices_begin()
  return M.devices_finish(prefetch)
end

function M.set_power(enabled)
  if not M.available() then return false, "bluetoothctl is not installed" end
  local ok, out = run("8 bluetoothctl power " .. (enabled and "on" or "off"))
  local lower = out:lower()
  if ok and (lower:match("succeeded") or not lower:match("failed") and not lower:match("error")) then
    return true
  end
  return false, clean_error(out)
end

function M.start_scan(seconds)
  if not M.available() then return false end
  seconds = tonumber(seconds) or 6
  local root = S.LOGS
  U.mkdir(root)
  U.spawn("timeout " .. tostring(seconds + 2) .. " bluetoothctl --timeout " ..
    tostring(seconds) .. " scan on",
    root .. "/bluetooth-scan.log", root .. "/bluetooth-scan.status")
  return true
end

function M.connect_command(addr)
  return "timeout 70 " .. U.shell_quote(S.ROOT .. "/bin/signal-de-bluetooth") ..
    " --connect " .. U.shell_quote(addr)
end

function M.pair_command(addr)
  local q = U.shell_quote(addr)
  return "LC_ALL=C timeout 25 bluetoothctl --agent NoInputNoOutput --timeout 20 pair " .. q ..
    " && LC_ALL=C timeout 8 bluetoothctl trust " .. q
end

local function run_raw(cmd)
  local ok, code, out = U.run("LC_ALL=C timeout " .. cmd .. " 2>&1", { log = "/dev/null" })
  return ok, U.strip_ansi(out or ""), code
end

function M.connected(addr)
  if not M.available() or not addr or addr == "" then return false end
  local ok, out = run_raw("4 bluetoothctl info " .. U.shell_quote(addr))
  return ok and out:match("Connected:%s*yes") ~= nil
end

local function connect_error(out)
  local err = clean_error(out)
  if err == "BlueZ request failed" then err = "Connection timed out" end
  return err
end

local function connect_once(addr, timeout_sec)
  local ok, out, code = run_raw(tostring(timeout_sec or 12) .. " bluetoothctl connect " ..
    U.shell_quote(addr))
  if M.connected(addr) then return true, out end
  local lower = out:lower()
  if ok and not lower:match("failed") and not lower:match("error") then
    return true, out
  end
  return false, out, lower, code
end

local function wait_connected(addr, seconds)
  local deadline = os.time() + (seconds or 8)
  repeat
    if M.connected(addr) then return true end
    os.execute("sleep 0.5")
  until os.time() >= deadline
  return M.connected(addr)
end

-- Connect to a device, recovering from BlueZ leaving a stale pending connect
-- (org.bluez.Error.InProgress / br-connection-busy after a failed A2DP setup).
-- First wait briefly in case another client or the headset itself is genuinely
-- connecting; then Device1.Disconnect() clears a stuck pending request even
-- when the device is disconnected.
local SKIP_FILE = S.CACHE .. "/bluetooth-autoconnect.skip"
local SKIP_SECONDS = 6 * 3600

function M.skip_autoconnect(addr)
  if not addr or addr == "" then return end
  U.mkdir(S.CACHE)
  U.write(SKIP_FILE, tostring(addr):upper() .. " " ..
    tostring(os.time() + SKIP_SECONDS) .. "\n")
end

function M.autoconnect_skipped(addr)
  local text = U.read(SKIP_FILE)
  if not text then return false end
  local saved_addr, until_time = text:match("^(%S+)%s+(%d+)")
  if not saved_addr or not until_time then return false end
  if saved_addr ~= tostring(addr):upper() then return false end
  if os.time() >= tonumber(until_time) then
    os.remove(SKIP_FILE)
    return false
  end
  return true
end

function M.clear_autoconnect_skip(addr)
  if not addr then return end
  local text = U.read(SKIP_FILE)
  local saved = text and text:match("^(%S+)%s+%d+")
  if saved and saved == tostring(addr):upper() then os.remove(SKIP_FILE) end
end

function M.connect(addr, opts)
  opts = opts or {}
  local emit = opts.log or function() end
  if not M.available() then return false, "bluetoothctl is not installed" end
  if M.connected(addr) then
    if not opts.auto then M.clear_autoconnect_skip(addr) end
    return true
  end
  for attempt = 1, 2 do
    emit("Attempting to connect to " .. tostring(addr))
    local ok, out, lower, code = connect_once(addr, opts.timeout or 12)
    if ok then
      if not opts.auto then M.clear_autoconnect_skip(addr) end
      return true, out
    end
    lower = lower or ""
    local busy = lower:match("inprogress") or lower:match("in progress") or
      lower:match("connection%-busy")
    local timed_out = code == 124
    if busy or timed_out then
      if busy then
        emit("Waiting for Bluetooth connection…")
        if wait_connected(addr, 8) then
          if not opts.auto then M.clear_autoconnect_skip(addr) end
          return true
        end
      elseif wait_connected(addr, 2) then
        if not opts.auto then M.clear_autoconnect_skip(addr) end
        return true
      end
      if attempt == 1 then
        emit("Clearing stale Bluetooth connection state")
        run_raw("6 bluetoothctl disconnect " .. U.shell_quote(addr))
        os.execute("sleep 1")
      else
        return false, busy and "connection already in progress" or "Connection timed out"
      end
    else
      return false, connect_error(out)
    end
  end
  emit("Retrying connection to " .. tostring(addr))
  local ok, out = connect_once(addr, opts.timeout or 8)
  if ok then
    if not opts.auto then M.clear_autoconnect_skip(addr) end
    return true, out
  end
  return false, connect_error(out)
end

local function device_action(action, addr)
  if not M.available() then return false, "bluetoothctl is not installed" end
  local ok, out = run("8 bluetoothctl " .. action .. " " .. U.shell_quote(addr))
  if ok and action_succeeded(out) then return true end
  return false, clean_error(out)
end

function M.disconnect(addr)
  local ok, err = device_action("disconnect", addr)
  if ok then M.skip_autoconnect(addr) end
  return ok, err
end

-- Clear a connection without opting out of auto-reconnect (used by the
-- auto-connect daemon when a connected device has no usable audio output).
function M.reset_connection(addr)
  local ok, out = run_raw("5 bluetoothctl disconnect " .. U.shell_quote(addr))
  return ok, clean_error(out)
end

function M.trust(addr) return device_action("trust", addr) end
function M.untrust(addr) return device_action("untrust", addr) end
function M.block(addr) return device_action("block", addr) end
function M.unblock(addr) return device_action("unblock", addr) end
function M.remove(addr) return device_action("remove", addr) end

return M
