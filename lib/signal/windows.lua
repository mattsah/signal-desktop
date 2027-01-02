-- Window actions shared by the unified launcher, CLI helper and keybindings.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

local function niri(args)
  return U.run("niri-sde msg action " .. args, { log = "/dev/null" })
end

local windows_cache = nil

-- Parsed Niri window list, cached for the lifetime of this short-lived process
-- so the launcher can reuse one query for focused window + window group.
local function windows_list()
  if windows_cache then return windows_cache end
  local ok, _, out = U.run("niri-sde msg --json windows 2>/dev/null", { log = "/dev/null" })
  local list = {}
  if ok and out and out ~= "" then
    local okd, decoded = pcall(Json.decode, out)
    if okd and type(decoded) == "table" then
      for _, w in ipairs(decoded) do
        if type(w) == "table" and w.id then
          list[#list + 1] = {
            id = w.id,
            pid = tonumber(w.pid),
            app_id = w.app_id or "",
            title = w.title or "",
            is_floating = w.is_floating == true,
            is_focused = w.is_focused == true,
          }
        end
      end
    end
  end
  windows_cache = list
  return list
end

local function windows_by_id()
  local map = {}
  for _, win in ipairs(windows_list()) do map[win.id] = win end
  return map
end

local function workspaces_list()
  local ok, _, out = U.run("niri-sde msg --json workspaces 2>/dev/null", { log = "/dev/null" })
  if not ok or not out or out == "" then return {} end
  local okd, decoded = pcall(Json.decode, out)
  if okd and type(decoded) == "table" then return decoded end
  return {}
end

local function active_window_id()
  for _, ws in ipairs(workspaces_list()) do
    if type(ws) == "table" and ws.is_focused and ws.active_window_id then
      return tonumber(ws.active_window_id)
    end
  end
  return nil
end

local function focused_window()
  local map = windows_by_id()
  for _, win in ipairs(windows_list()) do
    if win.is_focused then return win end
  end
  -- Opening the layer-shell launcher clears is_focused on windows, but the
  -- workspace keeps active_window_id; use it as the focused window fallback.
  local active = active_window_id()
  if active and map[active] then return map[active] end
  return nil
end

function M.focused()
  return focused_window()
end

-- Return the current window list (same cached snapshot as focused()).
function M.list()
  return windows_list()
end

-- Test hook for callers that mutate windows within one process.
function M.invalidate()
  windows_cache = nil
end

function M.maximize()
  return niri("maximize-column")
end

function M.maximize_edges()
  return niri("maximize-window-to-edges")
end

function M.float()
  return niri("toggle-window-floating")
end

function M.fullscreen()
  return niri("fullscreen-window")
end

function M.close()
  return niri("close-window")
end

local function move_adjacent(side)
  local win = focused_window()
  if not win then return false, "no focused window" end
  if win.is_floating then
    niri("toggle-window-floating")
  end
  local ok, err = niri("set-column-width 50%")
  if not ok then return false, err end
  if side == "left" then
    return niri("move-column-left")
  else
    return niri("move-column-right")
  end
end

function M.move_left()
  return move_adjacent("left")
end

function M.move_right()
  return move_adjacent("right")
end

local function move_edge(side)
  local win = focused_window()
  if not win then return false, "no focused window" end
  if win.is_floating then
    niri("toggle-window-floating")
  end
  local ok, err = niri("set-column-width 50%")
  if not ok then return false, err end
  if side == "left" then
    return niri("move-column-to-first")
  else
    return niri("move-column-to-last")
  end
end

function M.move_first()
  return move_edge("left")
end

function M.move_last()
  return move_edge("right")
end

local function workspace_bounds()
  local focused_output = nil
  local focused_idx = nil
  local workspaces = {}
  for _, ws in ipairs(workspaces_list()) do
    if type(ws) == "table" and ws.idx then
      local item = {
        output = ws.output or "",
        idx = tonumber(ws.idx),
        focused = ws.is_focused == true,
      }
      workspaces[#workspaces + 1] = item
      if item.focused then
        focused_output = item.output
        focused_idx = item.idx
      end
    end
  end
  if not focused_output then return nil end
  local min_idx, max_idx = nil, nil
  for _, item in ipairs(workspaces) do
    if item.output == focused_output then
      if not min_idx or item.idx < min_idx then min_idx = item.idx end
      if not max_idx or item.idx > max_idx then max_idx = item.idx end
    end
  end
  if not min_idx then return nil end
  return min_idx, max_idx, focused_idx
end

local function move_to_workspace_edge(edge)
  local win = focused_window()
  if not win then return false, "no focused window" end
  local min_idx, max_idx = workspace_bounds()
  if not min_idx then return false, "could not determine workspaces" end
  local target = edge == "top" and min_idx or max_idx
  return niri("move-column-to-workspace " .. tostring(target))
end

function M.move_to_top_workspace()
  return move_to_workspace_edge("top")
end

function M.move_to_bottom_workspace()
  return move_to_workspace_edge("bottom")
end

function M.move_to_workspace_up()
  local win = focused_window()
  if not win then return false, "no focused window" end
  local min_idx, max_idx, current_idx = workspace_bounds()
  if not min_idx or not max_idx then return false, "could not determine workspaces" end
  if current_idx and current_idx > min_idx then
    return niri("move-column-to-workspace-up")
  end
  if max_idx <= min_idx then return false, "no trailing workspace to promote" end
  -- At the top workspace, promote Niri's trailing empty workspace to the top.
  -- Give it a temporary name first so Niri's cleanup keeps it when moved to
  -- index 1 (empty unnamed workspaces get pruned), then move the active
  -- column/window up into it and clear the temporary name.
  local temp_name = "signal-tmp-" .. tostring(os.time()) .. "-" ..
    tostring(math.random(100000, 999999))
  local ok, err = niri("set-workspace-name --workspace " .. tostring(max_idx) ..
    " " .. temp_name)
  if not ok then return false, err end
  ok, err = niri("move-workspace-to-index --reference " .. tostring(max_idx) .. " 1")
  if not ok then
    niri("unset-workspace-name " .. tostring(max_idx))
    return false, err
  end
  local moved, move_err = niri("move-column-to-workspace-up")
  niri("unset-workspace-name")
  if not moved then return false, move_err end
  return true
end

function M.move_to_workspace_down()
  local win = focused_window()
  if not win then return false, "no focused window" end
  -- Niri keeps a trailing empty workspace; moving into it automatically
  -- inserts the next empty workspace below.
  return niri("move-column-to-workspace-down")
end

-- Back-compat aliases for older callers.
M.split_left = M.move_left
M.split_right = M.move_right

return M
