-- Suspend helper: optionally lock and confirm the lock screen before asking
-- logind to suspend (Before suspend: Lock / Keep unlocked).
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local Lock = require("signal.lock")
local Fade = require("signal.fade")

local M = {}

local function lock_before_suspend()
  return tostring(T.load_raw().lock_before_suspend or "on") ~= "off"
end

function M.run(log, opts)
  opts = opts or {}
  local should_lock = lock_before_suspend()
  if opts.dry_run then
    if should_lock then
      local bin, libdir = Lock.resolve_bin()
      print("lock before suspend: " .. (Lock.command(log, bin, libdir, {
        dry_run = true, allow_fallback = true,
      }) or "gtklock"))
      if not opts.no_fade then
        local ms = opts.idle and Fade.duration_ms() or Fade.standard_ms()
        print("fade to black: " .. tostring(ms) .. " ms")
      end
    else
      print("lock before suspend: skipped (keep unlocked)")
    end
    print("suspend: systemctl --no-block suspend")
    return true
  end
  if should_lock then
    local ok, info = Lock.run(log, {
      no_fade = opts.no_fade == true,
      wait = true,
      idle = opts.idle == true,
    })
    if not ok then
      if log then log("refusing to suspend: could not confirm lock screen") end
      return false
    end
    if info and info.canceled then
      if log then log("idle suspend canceled by user input") end
      return true
    end
    -- If locking started the slow fade-to-black, let it finish and reveal the
    -- lock screen before suspending so waking never shows a desktop snapshot.
    if info and info.fade_active then
      local ms = (info.fade_ms or Fade.standard_ms()) + 320
      if log then log("waiting for lock fade: " .. tostring(math.floor(ms + 0.5)) .. " ms") end
      Fade.sleep_ms(ms)
    end
    if info and (info.reveal_ms or 0) > 0 then
      Fade.sleep_ms(info.reveal_ms + 40)
    end
  elseif log then
    log("leaving session unlocked before suspend")
  end
  -- Make sure no held or in-progress fade snapshot remains across suspend.
  Fade.clear(log)
  local systemctl = U.which("systemctl") or "systemctl"
  local ok_suspend, _, out = U.run(U.shell_quote(systemctl) .. " --no-block suspend",
    { log = S.LOGS .. "/suspend.log" })
  if not ok_suspend then
    if log then log("suspend failed: " .. U.truncate(out or "", 200)) end
    return false
  end
  if log then log("suspend requested") end
  return true
end

return M
