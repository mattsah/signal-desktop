-- `signal-de-window`: focused-window actions backed by Niri.
local W = require("signal.windows")

local M = {}

local ACTIONS = {
  ["maximize"] = { W.maximize, "toggle maximize column (100%)" },
  ["maximize-edges"] = { W.maximize_edges, "toggle maximize window to edges" },
  ["float"] = { W.float, "toggle floating window" },
  ["fullscreen"] = { W.fullscreen, "toggle fullscreen" },
  ["close"] = { W.close, "close focused window" },
  ["move-left"] = { W.move_left, "move focused window one column left" },
  ["move-right"] = { W.move_right, "move focused window one column right" },
  ["move-first"] = { W.move_first, "move focused window to the left edge" },
  ["move-last"] = { W.move_last, "move focused window to the right edge" },
  ["move-to-workspace-up"] = { W.move_to_workspace_up, "move focused window up a workspace" },
  ["move-to-workspace-down"] = { W.move_to_workspace_down, "move focused window down a workspace" },
  ["move-to-top-workspace"] = { W.move_to_top_workspace, "move focused window to the top workspace" },
  ["move-to-bottom-workspace"] = { W.move_to_bottom_workspace, "move focused window to the bottom workspace" },
  ["split-left"] = { W.move_left, "move focused window one column left" },
  ["split-right"] = { W.move_right, "move focused window one column right" },
}

function M.main(args)
  local name = args and args[1]
  if not name or name == "--help" or name == "-h" then
    print("Usage: signal-de-window <action>")
    print("  maximize | maximize-edges | float | fullscreen | close | move-left | move-right | move-first | move-last | move-to-workspace-up | move-to-workspace-down | move-to-top-workspace | move-to-bottom-workspace")
    return
  end
  local entry = ACTIONS[name]
  if not entry then
    io.stderr:write("signal-de-window: unknown action '" .. tostring(name) .. "'\n")
    os.exit(2)
  end
  local ok, err = entry[1]()
  if not ok then
    io.stderr:write("signal-de-window: " .. entry[2] .. " failed: " .. tostring(err) .. "\n")
    os.exit(1)
  end
end

return M
