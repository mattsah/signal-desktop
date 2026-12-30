-- `signal-de-battery`: floating battery status dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-battery")
      print("  Opens/toggles the battery dropdown with per-battery status.")
      return
    end
  end
  if UI.close("battery") then return end
  UI.acquire("battery")
  local ok_gui, gui = pcall(require, "battery.gui")
  if not ok_gui then
    UI.release("battery")
    error(gui)
  end
  local ok_run, err = pcall(gui.run)
  UI.release("battery")
  if not ok_run then error(err) end
end

return M
