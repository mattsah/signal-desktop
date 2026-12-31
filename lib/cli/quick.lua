-- `signal-de-quick`: floating quick settings dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-quick [--toggle-airplane]")
      print("  Opens/toggles the Quick settings dropdown (session-only overrides).")
      print("  --toggle-airplane  Toggle Airplane mode without opening the dropdown.")
      return
    elseif a == "--toggle-airplane" then
      local Quick = require("signal.quick")
      if not Quick.airplane_available() then os.exit(1) end
      local ok, err = Quick.set_airplane(not Quick.airplane())
      if not ok then
        io.stderr:write("signal-de-quick: " .. tostring(err) .. "\n")
        os.exit(1)
      end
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
