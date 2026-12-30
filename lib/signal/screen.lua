-- Idle display helpers: dim brightness and fade-to-black monitor power-off.
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local Fade = require("signal.fade")

local M = {}

M.DIM_STATE = S.CACHE .. "/screen-dim.state"
M.PENDING_FILE = S.CACHE .. "/screen-off.pending"
M.ACTIVE_FILE = S.CACHE .. "/screen-off.active"

function M.brightnessctl()
  local envbin = os.getenv("SIGNAL_BRIGHTNESSCTL_BIN")
  if envbin and envbin ~= "" and U.exists(envbin) then return envbin end
  return U.which("brightnessctl")
end

local function brightnessctl_run(bin, args)
  local ok, _, out = U.run(U.shell_quote(bin) .. " " .. args,
    { log = "/dev/null" })
  return ok, U.trim(out or "")
end

function M.dim(log, opts)
  opts = opts or {}
  local raw = opts.raw or T.load_raw()
  local level = tonumber(raw.dim_brightness) or 30
  level = math.max(1, math.min(100, math.floor(level)))
  if opts.dry_run then
    print("dim screen: " .. tostring(level) .. "%")
    return true
  end
  local bin = M.brightnessctl()
  if not bin then
    if log then log("brightnessctl is not installed") end
    return false
  end
  U.mkdir(S.CACHE)
  if not U.exists(M.DIM_STATE) then
    local ok_get, current = brightnessctl_run(bin, "-q -m -c backlight get")
    if not ok_get or current == "" then
      if log then log("no backlight device found") end
      return false
    end
    assert(U.write(M.DIM_STATE, current .. "\n"))
  end
  local ok_set, out = brightnessctl_run(bin, "-q -c backlight set " ..
    tostring(level) .. "%")
  if not ok_set then
    if log then log("could not dim screen: " .. U.truncate(out, 160)) end
    return false
  end
  if log then log("screen dimmed to " .. tostring(level) .. "%") end
  return true
end

function M.restore(log, opts)
  opts = opts or {}
  if opts.dry_run then
    print("restore brightness and clear idle screen state")
    return true
  end
  local restored_screen = false
  if U.exists(M.PENDING_FILE) then
    os.remove(M.PENDING_FILE)
    Fade.clear(log)
    restored_screen = true
  end
  if U.exists(M.ACTIVE_FILE) then
    os.remove(M.ACTIVE_FILE)
    Fade.action({ "power-on-monitors" }, log)
    restored_screen = true
  end
  if restored_screen and log then log("cleared idle screen-off state") end

  local saved = U.read(M.DIM_STATE)
  if saved and U.trim(saved) ~= "" then
    local bin = M.brightnessctl()
    if bin then
      local ok, out = brightnessctl_run(bin, "-q -c backlight set " ..
        U.trim(saved))
      if not ok and log then
        log("could not restore brightness: " .. U.truncate(out, 160))
      end
    end
    os.remove(M.DIM_STATE)
    if log and bin then log("restored screen brightness") end
  end
  return true
end

local function new_token()
  return tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
end

function M.off(log, opts)
  opts = opts or {}
  local fade_ms = opts.no_fade and 0 or Fade.duration_ms()
  if opts.dry_run then
    if fade_ms > 0 then
      print("fade to black: " .. tostring(fade_ms) .. " ms")
    end
    print("niri-sde msg action power-off-monitors")
    if fade_ms > 0 then
      print("niri-sde msg action signal-clear-fade")
    end
    return true
  end
  local token = new_token()
  U.mkdir(S.CACHE)
  os.remove(M.PENDING_FILE)
  os.remove(M.ACTIVE_FILE)
  assert(U.write(M.PENDING_FILE, token .. "\n"))
  local cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-screen") ..
    " --off-worker " .. U.shell_quote(token)
  if opts.no_fade then cmd = cmd .. " --no-fade" end
  U.spawn_detached(cmd)
  return true
end

local function pending_matches(token)
  local text = U.read(M.PENDING_FILE)
  return text ~= nil and U.trim(text) == token
end

function M.off_worker(token, log, opts)
  opts = opts or {}
  if not token or token == "" then return false end
  if not pending_matches(token) then return true end
  local raw = T.load_raw()
  local ms = opts.no_fade and 0 or Fade.duration_ms(raw)
  local fade_ok = false
  if ms > 0 then
    fade_ok = Fade.fade_to_black(log, ms)
    local steps = math.max(1, math.floor(ms / 50 + 0.5))
    for _ = 1, steps do
      if not pending_matches(token) then
        if fade_ok then Fade.clear(log) end
        return true
      end
      os.execute("sleep 0.05")
    end
    if not pending_matches(token) then
      if fade_ok then Fade.clear(log) end
      return true
    end
  end
  os.remove(M.PENDING_FILE)
  assert(U.write(M.ACTIVE_FILE, token .. "\n"))
  local ok = Fade.action({ "power-off-monitors" }, log)
  if fade_ok then Fade.clear(log) end
  if log and ok then log("monitors powered off") end
  return ok
end

return M
