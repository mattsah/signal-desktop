-- `signal-de-logout`: immediate logout (fade to black and quit the Niri session).
local S = require("signal")
local U = require("signal.util")
local Logout = require("signal.logout")

local M = {}

function M.main(args)
  local dry_run = false
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-logout [--dry-run]")
      print("  Logs out immediately: fade to black and quit the Niri session.")
      print("  --dry-run print the planned fade and quit command without logging out.")
      return
    elseif a == "--dry-run" then
      dry_run = true
    end
  end
  local function log(line)
    if dry_run then
      print("signal-de-logout: " .. line)
    else
      io.stderr:write("signal-de-logout: " .. line .. "\n")
    end
  end
  if not Logout.perform(log, { dry_run = dry_run }) then os.exit(1) end
end

return M
