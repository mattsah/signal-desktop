-- Right-click handler for mako notifications. Shows a Signal-styled menu of the
-- notification's explicit actions plus an always-available "Dismiss" action;
-- selecting an action invokes it, and right-clicking never dismisses on its own.
local NA = require("signal.notification_actions")
local UI = require("signal.ui")

local M = {}

function M.main(args)
  local id = nil
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-notification-actions <notification-id>")
      print("  Opens a menu of a notification's actions (mako right-click handler).")
      return
    elseif not id and a:sub(1, 1) ~= "-" then
      id = a
    end
  end
  if not id or id == "" then return 1 end

  local info = NA.read(id)
  if not info then return 0 end

  UI.acquire("notification-actions")
  local ok_gui, gui = pcall(require, "notification_actions.gui")
  if not ok_gui then
    UI.release("notification-actions")
    error(gui)
  end
  local ok_run, err = pcall(gui.run, {
    id = id, app_name = info.app_name, summary = info.summary, body = info.body,
    items = NA.menu_items(info.actions, info.default_action),
  })
  UI.release("notification-actions")
  if not ok_run then error(err) end
end

return M
