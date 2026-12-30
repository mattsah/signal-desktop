-- `signal-de-power`: floating power action dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-power")
      print("  Opens/toggles the power action dropdown (lock, log out, suspend, reboot, shut down).")
      return
    end
  end
  -- Clicking the Waybar power icon again closes the open dropdown.
  if UI.close("power") then return end
  UI.acquire("power")
  local ok_gui, gui = pcall(require, "power.gui")
  if not ok_gui then
    UI.release("power")
    error(gui)
  end
  local ok_run, err = pcall(gui.run)
  UI.release("power")
  if not ok_run then error(err) end
end

return M
