-- Session-only quick settings overrides (quick dropdown).
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

local function state_dir()
  local runtime = os.getenv("XDG_RUNTIME_DIR")
  if runtime and runtime ~= "" then return runtime .. "/signal-de" end
  return S.CACHE
end

function M.state_path()
  return state_dir() .. "/quick-settings.json"
end

local function session_key()
  local sid = os.getenv("XDG_SESSION_ID") or ""
  local boot = U.trim(U.read("/proc/sys/kernel/random/boot_id") or "")
  return sid .. ":" .. boot
end

function M.load()
  local text = U.read(M.state_path())
  if not text or text == "" then return {} end
  local ok, data = pcall(Json.decode, text)
  if not ok or type(data) ~= "table" then return {} end
  if data.session ~= session_key() then return {} end
  return data
end

function M.save(state)
  state = state or {}
  state.session = session_key()
  U.mkdir(state_dir())
  U.write(M.state_path(), Json.encode(state) .. "\n")
end

function M.clear(key)
  local state = M.load()
  if state[key] == nil then return false end
  state[key] = nil
  M.save(state)
  return true
end

function M.keep_awake()
  return M.load().keep_awake == true
end

function M.set_keep_awake(enabled, log)
  local state = M.load()
  if enabled then
    state.keep_awake = true
  else
    state.keep_awake = nil
  end
  M.save(state)
  if enabled then
    pcall(function() require("signal.screen").restore(log) end)
  end
  local ok = require("signal.idle").refresh(log)
  return true, ok
end

function M.airplane()
  return M.load().airplane == true
end

function M.clear_airplane()
  local state = M.load()
  if state.airplane == nil and state.airplane_wifi == nil and
     state.airplane_bluetooth == nil then
    return
  end
  state.airplane = nil
  state.airplane_wifi = nil
  state.airplane_bluetooth = nil
  M.save(state)
end

function M.airplane_available()
  return require("signal.network").available() or
    require("signal.bluetooth").available()
end

function M.set_airplane(enabled)
  local state = M.load()
  local N = require("signal.network")
  local B = require("signal.bluetooth")
  local errors = {}
  if enabled then
    local wifi_available = N.available()
    local bt_available = B.available()
    local wifi_on = false
    if wifi_available then
      local ok, st = pcall(N.status)
      wifi_on = ok and type(st) == "table" and st.enabled == true
    end
    local bt_on = false
    if bt_available then
      local ok, st = pcall(B.status)
      bt_on = ok and type(st) == "table" and st.powered == true
    end
    state.airplane = true
    state.airplane_wifi = wifi_on
    state.airplane_bluetooth = bt_on
    M.save(state)
    if wifi_available then
      local ok, err = N.set_wifi(false)
      if not ok then errors[#errors + 1] = tostring(err or "Wi-Fi failed") end
    end
    if bt_available then
      local ok, err = B.set_power(false)
      if not ok then errors[#errors + 1] = tostring(err or "Bluetooth failed") end
    end
  else
    local wifi_restore = state.airplane_wifi ~= false
    local bt_restore = state.airplane_bluetooth ~= false
    state.airplane = nil
    state.airplane_wifi = nil
    state.airplane_bluetooth = nil
    M.save(state)
    if wifi_restore and N.available() then
      local ok, err = N.set_wifi(true)
      if not ok then errors[#errors + 1] = tostring(err or "Wi-Fi failed") end
    end
    if bt_restore and B.available() then
      local ok, err = B.set_power(true)
      if not ok then errors[#errors + 1] = tostring(err or "Bluetooth failed") end
    end
  end
  if #errors > 0 then return false, table.concat(errors, "; ") end
  return true
end

function M.touchpad_disabled()
  return M.load().touchpad_disabled == true
end

function M.set_touchpad_disabled(disabled, log)
  local Touchpad = require("signal.touchpad")
  local ok, err = Touchpad.set_disabled(disabled, log)
  if not ok then return false, err end
  local state = M.load()
  if disabled then
    state.touchpad_disabled = true
  else
    state.touchpad_disabled = nil
  end
  M.save(state)
  return true
end

function M.dnd_available()
  return U.which("makoctl") ~= nil
end

function M.dnd_enabled()
  if not M.dnd_available() then return false end
  local ok, _, out = U.run("makoctl mode 2>/dev/null", { log = "/dev/null" })
  if not ok then return false end
  for line in (out or ""):gmatch("[^\r\n]+") do
    if U.trim(line) == "do-not-disturb" then return true end
  end
  return false
end

function M.set_dnd(enabled)
  if not M.dnd_available() then
    return false, "makoctl is not available"
  end
  local flag = enabled and "-a" or "-r"
  local ok, _, out = U.run("makoctl mode " .. flag .. " do-not-disturb 2>&1",
    { log = "/dev/null" })
  if not ok then return false, U.trim(out or "makoctl failed") end
  return true
end

-- Number of currently undismissed notifications.
function M.notification_count()
  if not M.dnd_available() then return 0 end
  local ok, _, out = U.run("makoctl list 2>/dev/null", { log = "/dev/null" })
  if not ok then return 0 end
  local count = 0
  for line in (out or ""):gmatch("[^\r\n]+") do
    if line:match("^Notification %d+:") then count = count + 1 end
  end
  return count
end

function M.dismiss_all_notifications()
  if not M.dnd_available() then
    return false, "makoctl is not available"
  end
  local ok, _, out = U.run("makoctl dismiss --all 2>&1", { log = "/dev/null" })
  if not ok then return false, U.trim(out or "makoctl failed") end
  return true
end

return M
