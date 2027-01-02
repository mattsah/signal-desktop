-- `signal-de-calendar`: calendar/mail dropdown and background sync helper.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  args = args or {}
  local sync_only = false
  for _, a in ipairs(args) do
    if a == "--sync" then
      sync_only = true
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-calendar [--sync]")
      print("  Opens/toggles the calendar and mail dropdown, or syncs configured accounts.")
      return
    end
  end
  if sync_only then
    local C = require("signal.calendar")
    C.sync()
    return
  end
  -- Clicking the clock again closes the open dropdown.
  if UI.close("calendar") then return end
  -- Prepare cached events/mail before lua-lgi/GTK import so the first frame
  -- is populated instead of flashing a loading placeholder.
  local C = require("signal.calendar")
  local snapshot = C.dropdown_snapshot()
  UI.acquire("calendar")
  local ok_gui, gui = pcall(require, "calendar.gui")
  if not ok_gui then
    UI.release("calendar")
    error(gui)
  end
  local ok_run, err = pcall(gui.run, { snapshot = snapshot })
  UI.release("calendar")
  if not ok_run then error(err) end
end

return M
