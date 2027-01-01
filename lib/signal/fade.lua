-- Signal compositor fade actions (lock/logout transitions and theme reload).
-- Uses the patched Niri IPC actions when a live session is running; safely
-- reports false on older compositors so callers can continue without a fade.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")
local T = require("signal.theme")

local M = {}

-- Keep in sync with Niri's ui::fade::FADE_DURATION (shared by all fades).
M.LOCK_REVEAL_MS = 500
M.THEME_FADE_OUT_MS = 500
M.THEME_FADE_IN_MS = 500
-- Standard fade-out for explicit lock/logout (matches the shared fade timing).
M.FADE_OUT_MS = 500
-- Shared fade duration of the compositor blur-mask overlay (matches Niri's
-- FADE_DURATION); client panels animate alongside it with the same curve.
M.OVERLAY_FADE_MS = 500

-- Smoothstep easing matching Niri's ui::fade::ease.
function M.ease(p)
  p = math.max(0, math.min(1, tonumber(p) or 0))
  return p * p * (3 - 2 * p)
end

function M.niri_bin()
  local local_bin = S.LOCAL_BIN .. "/niri-sde"
  if U.exists(local_bin) then return local_bin end
  if U.exists(D.NIRI_BIN) then return D.NIRI_BIN end
  return U.which("niri-sde")
end

-- User-configurable fade duration: only used for the interruptable idle
-- fades (auto lock, screen off, idle suspend).
function M.duration_ms(raw)
  raw = raw or T.load_raw()
  local ms = tonumber(raw.lock_fade_ms)
  if not ms or ms < 0 then ms = 2000 end
  return math.floor(ms)
end

-- Uniform fade-out duration for explicit user-initiated lock/logout.
function M.standard_ms()
  return M.FADE_OUT_MS
end

function M.action(args, log)
  local socket = os.getenv("NIRI_SOCKET")
  if not socket or socket == "" then return false end
  local bin = M.niri_bin()
  if not bin then return false end
  local parts = { U.shell_quote(bin), "msg", "action" }
  for _, a in ipairs(args) do parts[#parts + 1] = U.shell_quote(a) end
  local ok, _, out = U.run(table.concat(parts, " "), { log = "/dev/null" })
  if not ok and log then
    log("fade action unavailable: " .. U.truncate(out or "", 160))
  end
  return ok
end

function M.sleep_ms(ms)
  local sec = math.max(0, tonumber(ms) or 0) / 1000
  if sec > 0 then os.execute(string.format("sleep %.3f", sec)) end
end

function M.lock_fade(log, opts)
  opts = opts or {}
  if opts.no_fade then return false, 0 end
  local ms = opts.duration_ms or M.duration_ms()
  if ms <= 0 then return false, 0 end
  local ok = M.action({
    "signal-lock-fade", "--duration-ms", tostring(ms),
  }, log)
  if ok and log then log("lock fade to black: " .. tostring(ms) .. " ms") end
  return ok, ms
end

function M.idle_lock_fade(log, opts)
  opts = opts or {}
  local ms = opts.duration_ms or M.duration_ms()
  if ms <= 0 then return false, 0 end
  local ok = M.action({
    "signal-idle-lock-fade",
    "--duration-ms", tostring(ms),
    "--cancel-path", tostring(opts.cancel_path or ""),
  }, log)
  if ok and log then
    log("idle lock warning fade: " .. tostring(ms) .. " ms (cancelable)")
  end
  return ok, ms
end

function M.reveal_lock_fade(log)
  local ok = M.action({ "signal-reveal-lock-fade" }, log)
  if ok and log then log("revealing lock screen") end
  return ok
end

-- Central Niri blur/mask overlay: full-screen blurred desktop + scrim that
-- fades in/out and blocks input to everything beneath it. Used by the power
-- menu and wallpaper selector; the Super-hold shortcut helper triggers the
-- same overlay from inside Niri.
function M.blur_mask_in(log)
  local ok = M.action({ "signal-blur-mask-in" }, log)
  if ok and log then log("blur mask in") end
  return ok
end

function M.blur_mask_out(log)
  local ok = M.action({ "signal-blur-mask-out" }, log)
  if ok and log then log("blur mask out") end
  return ok
end

function M.fade_to_black(log, ms)
  ms = ms or M.duration_ms()
  if ms <= 0 then return false, 0 end
  local ok = M.action({
    "signal-fade-to-black", "--duration-ms", tostring(ms),
  }, log)
  if ok and log then log("fade to black: " .. tostring(ms) .. " ms") end
  return ok, ms
end

function M.clear(log)
  local ok = M.action({ "signal-clear-fade" }, log)
  if ok and log then log("cleared fade overlay") end
  return ok
end

return M
