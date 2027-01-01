-- `signal-de-reload`: hot-reload a live Signal session without logging out.
local R = require("signal.reload")
local C = require("cli.init")

local M = {}

function M.main(args)
  local theme_only = false
  local dry_run = false
  local hotplug = false
  for _, a in ipairs(args) do
    if a == "--theme-only" then theme_only = true
    elseif a == "--dry-run" then dry_run = true
    elseif a == "--hotplug" then hotplug = true
    else C.exit_error("signal-de-reload: unknown option '" .. a .. "'", 2) end
  end

  local log = function(line)
    if dry_run or line ~= "theme rendered" then
      io.write("signal-de-reload: " .. line .. "\n")
    end
  end
  local ok = R.reload(log, { dry_run = dry_run, theme_only = theme_only, hotplug = hotplug })
  if not ok then os.exit(1) end
  if not dry_run and not os.getenv("NIRI_SOCKET") then
    io.write("signal-de-reload: configs rendered (not inside a live Signal session)\n")
  end
end

return M
