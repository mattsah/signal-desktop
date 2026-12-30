-- `signal-de-wifi`: floating Wi-Fi network dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-wifi")
      print("  Opens/toggles the Wi-Fi network dropdown (NetworkManager via nmcli).")
      return
    end
  end
  -- Clicking the Waybar network icon again closes the open dropdown.
  if UI.close("wifi") then return end
  UI.acquire("wifi")
  local ok_gui, gui = pcall(require, "wifi.gui")
  if not ok_gui then
    UI.release("wifi")
    error(gui)
  end
  local ok_run, err = pcall(gui.run)
  UI.release("wifi")
  if not ok_run then error(err) end
end

return M
