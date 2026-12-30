-- `signal-de-logout`: Signal-styled 30-second logout confirmation with immediate
-- Log Out, Cancel/Escape, and auto-logout at zero.
local S = require("signal")
local U = require("signal.util")
local UI = require("signal.ui")
local Logout = require("signal.logout")

local M = {}

function M.main(args)
  local dry_run = false
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-logout [--dry-run]")
      print("  Shows the Signal logout confirmation (30s countdown, immediate Log Out).")
      print("  --dry-run print the planned fade and compositor quit command without logging out.")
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
  if dry_run then
    if not Logout.perform(log, { dry_run = true }) then os.exit(1) end
    return
  end
  UI.acquire("logout")
  local ok_gui, gui = pcall(require, "logout.gui")
  if not ok_gui then
    UI.release("logout")
    error(gui)
  end
  local ok_run, should_logout = pcall(gui.run)
  UI.release("logout")
  if not ok_run then error(should_logout) end
  if should_logout then
    Logout.perform(log)
  end
end

return M
