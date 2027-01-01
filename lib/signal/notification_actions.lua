-- Notification actions: read a mako notification's summary, body and explicit
-- (non-default) actions, and map action titles to Material Icons glyphs. Pure
-- parsing lives here for tests; the GTK menu that renders these is in
-- lib/notification_actions/gui.lua.
local U = require("signal.util")
local JSON = require("signal.json")

local M = {}

-- Parse `makoctl list` output for the notification with the given id, returning
-- { app_name=, summary=, actions={ {key=, title=}, ... } } with the "default"
-- action excluded. Order of actions is preserved. Pure for tests.
function M.parse(text, target_id)
  local info = { app_name = nil, summary = nil, body = nil, actions = {}, default_action = nil }
  local in_target = false
  local in_actions = false
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local nid = line:match("^Notification (%d+):")
    if nid then
      in_target = (tonumber(nid) == target_id)
      in_actions = false
      if in_target then
        info.summary = line:match("^Notification %d+: (.*)$")
      end
    elseif in_target then
      local app = line:match("^%s*App name: (.*)$")
      if app and info.app_name == nil then info.app_name = app end
      if line:match("^%s*Actions:") then
        in_actions = true
      elseif in_actions then
        local key, title = line:match("^%s*([^:]+):%s*(.*)$")
        if key then
          if key == "default" then
            -- A titled default action is a real menu item; a title-less one
            -- (Geary) is just the left-click marker and is dropped.
            if title ~= "" then
              info.default_action = { key = key, title = title }
            end
          else
            info.actions[#info.actions + 1] = { key = key, title = title }
          end
        end
      end
    end
  end
  -- mako stores actions by prepending to a linked list, so `makoctl list`
  -- returns them in reverse order. Restore the order the app declared them.
  for i = 1, math.floor(#info.actions / 2) do
    local j = #info.actions - i + 1
    info.actions[i], info.actions[j] = info.actions[j], info.actions[i]
  end
  return info
end

-- Backward-compatible accessor used by the parser tests.
function M.non_default_actions(text, target_id)
  return M.parse(text, target_id).actions
end

-- Parse `busctl --json=short call ... ListNotifications` output and return the
-- body of the notification with the given id (makoctl list omits the body).
-- Pure for tests.
function M.parse_busctl_body(text, target_id)
  local ok, obj = pcall(JSON.decode, text)
  if not ok or type(obj) ~= "table" or type(obj.data) ~= "table" then return nil end
  local notifs = obj.data[1]
  if type(notifs) ~= "table" then return nil end
  for _, n in ipairs(notifs) do
    if n and n.id and n.id.data == target_id and n.body then
      return n.body.data
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Action title -> icon glyph
-- ---------------------------------------------------------------------------

-- Common notification action titles mapped to Material Icons glyphs, in match
-- priority order (multi-word keywords before their single-word substrings).
local ACTION_ICON_RULES = {
  { "mark as unread", "\u{f18a}" },
  { "mark as read",   "\u{f18c}" },
  { "delete forever", "\u{e92b}" },
  { "open in browser","\u{e89d}" },
  { "reply all",      "\u{e15f}" },
  { "open",           "\u{e89e}" },
  { "view",           "\u{e8f4}" },
  { "show",           "\u{e8f4}" },
  { "reply",          "\u{e15e}" },
  { "delete",         "\u{e872}" },
  { "remove",         "\u{e872}" },
  { "archive",        "\u{e149}" },
  { "unarchive",      "\u{e169}" },
  { "call",           "\u{e0b0}" },
  { "phone",          "\u{e0cd}" },
  { "chat",           "\u{e0b7}" },
  { "message",        "\u{e0c9}" },
  { "mail",           "\u{e158}" },
  { "share",          "\u{e80d}" },
  { "copy",           "\u{e14d}" },
  { "save",           "\u{e161}" },
  { "download",       "\u{f090}" },
  { "upload",         "\u{f09b}" },
  { "play",           "\u{e037}" },
  { "pause",          "\u{e034}" },
  { "stop",           "\u{e047}" },
  { "next",           "\u{e044}" },
  { "previous",       "\u{e045}" },
  { "snooze",         "\u{e046}" },
  { "accept",         "\u{e5ca}" },
  { "approve",        "\u{e5ca}" },
  { "decline",        "\u{e5cd}" },
  { "reject",         "\u{e5cd}" },
  { "dismiss",        "\u{e5cd}" },
  { "close",          "\u{e5cd}" },
  { "done",           "\u{e876}" },
  { "complete",       "\u{e876}" },
}

local FALLBACK_GLYPH = "\u{e8b8}" -- open_in_new: generic action

-- Return the Material Icons glyph for an action title, falling back to a
-- generic action glyph when the title isn't recognized. Pure for tests.
function M.action_glyph(title)
  local key = (title or ""):lower()
  for _, rule in ipairs(ACTION_ICON_RULES) do
    if key:find(rule[1], 1, true) then
      return rule[2]
    end
  end
  return FALLBACK_GLYPH
end

-- Build the menu items for a notification: a titled default action first (with
-- a matched icon), then the explicit actions, then an always-available
-- "Dismiss" meta-action. A title-less default (Geary) is left-click only and is
-- never a menu item. Pure for tests.
function M.menu_items(actions, default_action)
  local items = {}
  if default_action and default_action.title ~= "" then
    items[#items + 1] = { key = "default", title = default_action.title,
      glyph = M.action_glyph(default_action.title) }
  end
  for _, a in ipairs(actions or {}) do
    items[#items + 1] = { key = a.key, title = a.title, glyph = M.action_glyph(a.title) }
  end
  items[#items + 1] = { dismiss = true, title = "Dismiss", glyph = "\u{e5cd}" }
  return items
end

-- D-Bus method that returns every notification with its body (makoctl list
-- omits the body). Kept as a constant for the read helper.
local BUSCTL_LIST = "busctl --user --json=short call org.freedesktop.Notifications " ..
  "/fr/emersion/Mako fr.emersion.Mako ListNotifications 2>/dev/null"

-- Read a notification's summary, body and actions, or nil when makoctl fails.
function M.read(id)
  local nid = tonumber(id)
  local ok, _, out = U.run("makoctl list 2>/dev/null", { log = "/dev/null" })
  if not ok or not out or out == "" then return nil end
  local info = M.parse(out, nid)
  local bok, _, bout = U.run(BUSCTL_LIST, { log = "/dev/null" })
  if bok and bout and bout ~= "" then
    info.body = M.parse_busctl_body(bout, nid)
  end
  return info
end

return M
