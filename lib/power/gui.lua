-- Floating power dropdown opened from the Waybar power button.
-- Offers only session/system power actions and matches the visual language of
-- Signal's other custom dropdowns (Cairo/Pango from ~/.config/signal-de/theme.conf).
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

local ACTIONS = {
  { id = "lock", title = "Lock Screen", subtitle = "Lock the session",
    glyph = "\u{e897}" },
  { id = "logout", title = "Log Out", subtitle = "Exit the Signal / Niri session",
    glyph = "\u{e9ba}" },
  { id = "suspend", title = "Suspend", subtitle = "Put the computer to sleep",
    glyph = "\u{ef44}" },
  { id = "reboot", title = "Reboot", subtitle = "Restart the computer",
    glyph = "\u{f053}" },
  { id = "shutdown", title = "Shut Down", subtitle = "Power off the computer",
    glyph = "\u{e8ac}" },
}

function M.run()
  UIKit.init_app("signal-de-power", "Power")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Power",
    namespace = "signal-de-power",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local padding, button_padding = m.padding, m.button_padding
  local corner, base_font = m.corner, m.base_font
  local gap, tight, bar_h = m.gap, m.tight, m.bar_h

  -- All text uses the interface font size; hierarchy comes from weight/color.
  local desc_title = UIKit.make_desc(t.font, base_font, true)
  local desc_label = UIKit.make_desc(t.font, base_font, true)
  local desc_text = UIKit.make_desc(t.font, base_font, false)
  local desc_sub = UIKit.make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.5 + 0.5))

  local panel_w = math.min(360, math.max(300, math.floor(SW * 0.16)))
  local panel_x, panel_top = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    selected = 0, -- 0 = no item selected until hover/keyboard
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
  }

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function activate(action)
    if not action or closing then return end
    local systemctl = U.which("systemctl") or "systemctl"
    local function log_activate(line)
      local f = io.open(S.LOGS .. "/power.log", "a")
      if f then
        f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. line .. "\n")
        f:close()
      end
    end
    log_activate("action: " .. tostring(action.id))
    local cmd
    if action.id == "lock" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-lock")
    elseif action.id == "logout" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-logout")
    elseif action.id == "suspend" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-suspend")
    elseif action.id == "reboot" then
      cmd = U.shell_quote(systemctl) .. " reboot"
    elseif action.id == "shutdown" then
      cmd = U.shell_quote(systemctl) .. " poweroff"
    else
      return
    end
    U.spawn_detached(cmd)
    finish()
  end

  local function build_layout(cr)
    local L = { hits = {}, x = panel_x }
    local inner_w = panel_w - 2 * padding
    local x = panel_x + padding
    local y = panel_top + padding

    local title_layout, _, title_h = UIKit.layout_text(cr, "Power", desc_label, inner_w)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h + tight

    local user = os.getenv("USER") or ""
    local host = (GLib.get_host_name and GLib.get_host_name()) or ""
    local status_text = user ~= "" and (user .. (host ~= "" and ("@" .. host) or ""))
      or (host ~= "" and host or "Session")
    local status_layout, _, status_h = UIKit.layout_text(cr, status_text, desc_sub, inner_w)
    L.status = { layout = status_layout, x = x, y = y, h = status_h }
    y = y + status_h + gap

    L.divider_y = y
    y = y + gap

    local _, sample_h, _, sub_sample_h, row_h =
      UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
    local row_gap = gap
    local row_step = row_h + row_gap
    L.sample_h = sample_h
    L.sub_sample_h = sub_sample_h
    L.rows = {}
    for i, action in ipairs(ACTIONS) do
      local row = {
        x = x, y = y + (i - 1) * row_step, w = inner_w, h = row_h,
        kind = "action", action = action, index = i,
      }
      L.rows[#L.rows + 1] = row
      L.hits[#L.hits + 1] = row
    end
    y = y + #ACTIONS * row_h + (#ACTIONS - 1) * row_gap

    L.h = y + padding - panel_top
    L.panel_rect = { x = panel_x, y = panel_top, w = panel_w, h = L.h }
    state.panel = L.panel_rect
    return L
  end

  local function draw(_, cr)
    local alloc = area:get_allocation()
    if alloc.width <= 0 or alloc.height <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)

    local L = build_layout(cr)
    state.hits = L.hits

    UIKit.draw_panel(cr, L.x, L.panel_rect.y, L.panel_rect.w, L.panel_rect.h, corner, t)
    UIKit.draw_text(cr, L.title.layout, L.title.x, L.title.y, t.fg, 1)
    UIKit.draw_text(cr, L.status.layout, L.status.x, L.status.y, t.muted, 1)
    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)

    local icon_col = math.max(L.sample_h, button_padding)
    for _, row in ipairs(L.rows) do
      local action = row.action
      local hover = UIKit.point_in(row, state.pointer.x, state.pointer.y)
      local selected = row.index == state.selected
      local active = hover or selected
      if active then UIKit.draw_row_highlight(cr, row, t, corner) end
      Icons.draw_centered(cr, action.glyph,
        math.floor(row.x + button_padding + icon_col / 2),
        math.floor(row.y + row.h / 2),
        desc_icon, active and t.accent or t.muted, 1)

      local text_x = row.x + button_padding + icon_col + gap
      local text_w = math.max(40, row.x + row.w - button_padding - text_x)
      local title_layout, _, title_h =
        UIKit.layout_text(cr, action.title, desc_title, text_w)
      local sub_layout = UIKit.layout_text(cr, action.subtitle, desc_sub, text_w)
      local title_y = row.y +
        math.floor((row.h - (title_h + tight + L.sub_sample_h)) / 2)
      UIKit.draw_text(cr, title_layout, text_x, title_y, t.fg, 1)
      UIKit.draw_text(cr, sub_layout, text_x, title_y + title_h + tight,
        active and t.accent or t.muted, 1)
    end

    return true
  end

  area.on_draw = draw

  local function hit_at(x, y)
    for _, h in ipairs(state.hits) do
      if UIKit.point_in(h, x, y) then return h end
    end
    return nil
  end

  local function handle_click(x, y)
    if not state.panel or not UIKit.point_in(state.panel, x, y) then
      finish()
      return true
    end
    local hit = hit_at(x, y)
    if hit and hit.kind == "action" then
      activate(hit.action)
    end
    return true
  end

  area.on_button_press_event = function(_, event)
    area:grab_focus()
    state.pointer.x, state.pointer.y = event.x, event.y
    return handle_click(event.x, event.y)
  end

  area.on_motion_notify_event = function(_, event)
    state.pointer.x, state.pointer.y = event.x, event.y
    area:queue_draw()
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      finish()
      return true
    elseif k == Gdk.KEY_Down or k == Gdk.KEY_j then
      state.selected = math.min(#ACTIONS, state.selected + 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
      state.selected = math.max(0, state.selected - 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Home then
      state.selected = 1
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_End then
      state.selected = #ACTIONS
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      local action = ACTIONS[state.selected]
      if action then activate(action) end
      return true
    end
    return false
  end

  area.on_key_press_event = function(_, event) return handle_key(event) end
  win.on_key_press_event = function(_, event) return handle_key(event) end

  UIKit.present(surface, {
    exclude_top = true,
    bar_h = bar_h,
    is_closing = function() return closing end,
  })

  Gtk.main()
  if win then win:destroy() end
end

return M
