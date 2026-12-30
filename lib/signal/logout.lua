-- Post-confirmation logout action: fade to black, ask Niri to quit the session,
-- and clear the fade overlay if quitting fails.
local S = require("signal")
local U = require("signal.util")
local Fade = require("signal.fade")

local M = {}

function M.niri_bin()
  return Fade.niri_bin() or U.which("niri-sde") or "/usr/local/bin/niri-sde"
end

function M.quit_command(bin)
  return U.shell_quote(bin or M.niri_bin()) ..
    " msg action quit --skip-confirmation"
end

-- Perform the actual logout sequence. opts.dry_run reports the planned fade and
-- compositor command without touching the session (used by diagnostics/tests).
function M.perform(log, opts)
  opts = opts or {}
  log = log or function() end
  local fade_ms = Fade.standard_ms()
  if opts.dry_run then
    if fade_ms > 0 and not opts.no_fade then
      log("fade to black: " .. tostring(fade_ms) .. " ms")
    end
    log("run: " .. M.quit_command(opts.niri_bin))
    return true
  end
  local faded, ms = false, 0
  if not opts.no_fade then
    faded, ms = Fade.fade_to_black(log, Fade.standard_ms())
    if faded then Fade.sleep_ms(ms + 80) end
  end
  local ok = U.run(M.quit_command(opts.niri_bin) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok and faded then Fade.clear(log) end
  return ok
end

return M
