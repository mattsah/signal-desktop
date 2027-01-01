-- System power actions shared by the power menu and launcher. Reboot/shutdown
-- fade every monitor to black through Niri's compositor overlay before asking
-- systemd, then keep the overlay held while the session shuts down.
local U = require("signal.util")
local Fade = require("signal.fade")

local M = {}

function M.command(action, systemctl)
  systemctl = systemctl or U.which("systemctl") or "systemctl"
  if action == "reboot" then
    return U.shell_quote(systemctl) .. " --no-block reboot"
  elseif action == "shutdown" then
    return U.shell_quote(systemctl) .. " --no-block poweroff"
  end
  return nil
end

-- Trigger a system power action. `log` is a line callback; opts.systemctl,
-- opts.no_fade, opts.settle_ms, opts.dry_run and opts.output_log are for tests
-- and diagnostics. Returns true when systemd accepted the request.
function M.run(action, log, opts)
  opts = opts or {}
  log = log or function() end
  local cmd = M.command(action, opts.systemctl)
  if not cmd then
    log("unknown power action: " .. tostring(action))
    return false
  end
  if opts.dry_run then
    log("would fade to black: " .. tostring(Fade.standard_ms()) .. " ms")
    log("run: " .. cmd)
    return true
  end
  local faded, ms = false, 0
  if not opts.no_fade then
    faded, ms = Fade.fade_to_black(log, Fade.standard_ms())
    if faded then Fade.sleep_ms(ms + (opts.settle_ms or 120)) end
  end
  local ok, _, out = U.run(cmd, { log = opts.output_log or "/dev/null" })
  if not ok then
    if faded then Fade.clear(log) end
    log("system power failed: " .. U.truncate(out or "", 240))
    return false, out
  end
  log("system power requested: " .. tostring(action))
  return true
end

return M
