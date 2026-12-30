-- `signal-de-media`: floating media/volume/device dropdown for Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  local action = nil
  local daemon = false
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-media [--action play-pause|play|pause|stop|next|previous]")
      print("  Opens/toggles the media, output-device and volume dropdown.")
      print("  With --action, controls the currently active media player (for media keys).")
      return
    elseif a == "--volume-daemon" then
      daemon = true
    elseif a == "--action" then
      action = args[i + 1]
      i = i + 1
    end
    i = i + 1
  end
  if daemon then
    require("media.volume_daemon").run()
    return
  end
  if action then
    require("signal.audio").media_action(action)
    return
  end
  -- Clicking the Waybar volume module again closes the open dropdown.
  if UI.close("media") then return end
  UI.acquire("media")
  local ok_gui, gui = pcall(require, "media.gui")
  if not ok_gui then
    UI.release("media")
    error(gui)
  end
  local ok_run, err = pcall(gui.run)
  UI.release("media")
  if not ok_run then error(err) end
end

return M
