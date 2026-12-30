-- `signal-de-quick`: floating quick settings dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-quick")
      print("  Opens/toggles the Quick settings dropdown (session-only overrides).")
      return
    end
  end
  if UI.close("quick") then return end
  UI.acquire("quick")
  local ok_gui, gui = pcall(require, "quick.gui")
  if not ok_gui then
    UI.release("quick")
    error(gui)
  end
  local ok_run, err = pcall(gui.run)
  UI.release("quick")
  if not ok_run then error(err) end
end

return M
