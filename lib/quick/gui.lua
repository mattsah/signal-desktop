-- Floating quick settings dropdown opened from the Waybar lightning icon.
-- Toggles are session-only overrides; they reset on logout/reboot.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local Quick = require("signal.quick")
local Touchpad = require("signal.touchpad")
local UI = require("signal.ui")
local UIKit = require("signal.uikit")

local M = {}

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text
local point_in = UIKit.point_in

function M.run()
  UIKit.init_app("signal-de-quick", "Quick settings")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Quick settings",
    namespace = "signal-de-quick",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local padding, button_padding = m.padding, m.button_padding
  local button_padding_v = m.button_padding_v
  local corner, base_font = m.corner, m.base_font
  local gap, tight, bar_h = m.gap, m.tight, m.bar_h

  local desc_title = make_desc(t.font, base_font, true)
  local desc_label = make_desc(t.font, base_font, true)
  local desc_text = make_desc(t.font, base_font, false)
  local desc_sub = make_desc(t.font, base_font, false)

  local panel_w = UIKit.dropdown_width(m, SW)
  local panel_x, panel_top = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    items = {},
    selected = 0,
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    error = "",
    notifications = 0,
  }

  local function refresh_items()
    local dnd_available = Quick.dnd_available()
    local items = {
      {
        id = "dnd",
        title = "Do not disturb",
        subtitle = dnd_available and "Hide notifications" or "Notifications unavailable",
        active = dnd_available and Quick.dnd_enabled() or false,
        disabled = not dnd_available,
      },
      {
        id = "airplane",
        title = "Airplane mode",
        subtitle = "Disable Wi-Fi and Bluetooth",
        active = Quick.airplane(),
        disabled = not Quick.airplane_available(),
      },
    }
    if Touchpad.available() then
      items[#items + 1] = {
        id = "touchpad",
        title = "Disable touchpad",
        subtitle = "Prevent accidental touches",
        active = Quick.touchpad_disabled(),
      }
    end
    items[#items + 1] = {
      id = "keep_awake",
      title = "Stay awake",
      subtitle = "Disable all idle timers (lock, suspend, etc)",
      active = Quick.keep_awake(),
    }
    state.items = items
  end
  refresh_items()

  local function refresh_notifications()
    state.notifications = Quick.notification_count()
  end
  refresh_notifications()

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function toggle_item(item)
    if not item or item.disabled then return end
    state.error = ""
    if item.id == "keep_awake" then
      local _, idle_ok = Quick.set_keep_awake(not item.active, function(line)
        io.stderr:write("signal-de-quick: " .. tostring(line) .. "\n")
      end)
      if not idle_ok then
        state.error = "Idle service could not be restarted"
      end
    elseif item.id == "airplane" then
      local ok, err = Quick.set_airplane(not item.active)
      if not ok then state.error = tostring(err) end
    elseif item.id == "touchpad" then
      local ok, err = Quick.set_touchpad_disabled(not item.active, function(line)
        io.stderr:write("signal-de-quick: " .. tostring(line) .. "\n")
      end)
      if not ok then state.error = tostring(err) end
    elseif item.id == "dnd" then
      local ok, err = Quick.set_dnd(not item.active)
      if not ok then state.error = tostring(err) end
    end
    refresh_items()
    area:queue_draw()
  end

  local function build_layout(cr)
    local L = { hits = {}, x = panel_x }
    local inner_w = panel_w - 2 * padding
    local x = panel_x + padding
    local y = panel_top + padding

    -- Notifications section (only while there are undismissed notifications).
    if state.notifications > 0 then
      local n_title_layout, _, n_title_h =
        layout_text(cr, "Notifications", desc_label, inner_w)
      L.notif_title = { layout = n_title_layout, x = x, y = y, h = n_title_h }
      y = y + n_title_h + gap

      local btn_text = state.notifications == 1 and "Dismiss Notification"
        or ("Dismiss All (" .. state.notifications .. ")")
      local btn_layout =
        layout_text(cr, btn_text, desc_label, math.max(20, inner_w - 2 * button_padding))
      local btn_box_h = math.max(30, math.floor(button_padding_v * 2 +
        base_font * 96 / 72 * 1.25))
      local rect = {
        x = x, y = y, w = inner_w, h = btn_box_h,
        kind = "dismiss", layout = btn_layout,
      }
      L.hits[#L.hits + 1] = rect
      L.notif_button = rect
      y = y + btn_box_h + gap

      L.notif_divider_y = y
      y = y + gap
    end

    local title_layout, _, title_h = layout_text(cr, "Quick settings", desc_label, inner_w)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h + tight

    local sub_layout, _, sub_h = layout_text(cr, "Session only · reset on logout",
      desc_sub, inner_w)
    L.subtitle = { layout = sub_layout, x = x, y = y, h = sub_h }
    y = y + sub_h + gap

    L.divider_y = y
    y = y + gap

    local _, sample_h, _, sub_sample_h, row_h =
      UIKit.measure_row(cr, desc_title, desc_sub, tight, button_padding)
    local row_step = row_h + gap
    L.sample_h = sample_h
    L.sub_sample_h = sub_sample_h
    L.rows = {}

    local sw_h = math.max(18, math.floor(base_font * 96 / 72 * 1.55 + 0.5))
    local sw_w = math.max(34, math.floor(sw_h * 1.85))
    for i, item in ipairs(state.items) do
      local row = {
        x = x, y = y + (i - 1) * row_step, w = inner_w, h = row_h,
        kind = "toggle", item = item, index = i,
      }
      row.toggle = {
        x = row.x + row.w - button_padding - sw_w,
        y = row.y + math.floor((row.h - sw_h) / 2),
        w = sw_w, h = sw_h,
      }
      L.rows[#L.rows + 1] = row
      L.hits[#L.hits + 1] = row
    end
    y = y + #state.items * row_step - gap

    if state.error and state.error ~= "" then
      y = y + gap
      local err_layout, _, err_h = layout_text(cr, state.error, desc_sub, inner_w)
      L.error = { layout = err_layout, x = x, y = y, h = err_h }
      y = y + err_h
    end

    L.h = y + padding - panel_top
    L.panel_rect = { x = panel_x, y = panel_top, w = panel_w, h = L.h }
    state.panel = L.panel_rect
    return L
  end

  local function draw_toggle(cr, toggle, active, alpha)
    cr:new_path()
    rounded_rect(cr, toggle.x, toggle.y, toggle.w, toggle.h, toggle.h / 2)
    set_color(cr, active and t.accent or t.surface_alt, alpha or 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, active and t.accent or t.border, alpha or 1)
    cr:stroke()
    local knob_r = math.max(3,
      toggle.h / 2 - math.max(2, math.floor(gap / 5 + 0.5)))
    local knob_x = active and (toggle.x + toggle.w - toggle.h / 2)
      or (toggle.x + toggle.h / 2)
    cr:new_path()
    cr:arc(knob_x, toggle.y + toggle.h / 2, knob_r, 0, 2 * math.pi)
    set_color(cr, active and t.accent_fg or t.muted, alpha or 1)
    cr:fill()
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

    if L.notif_title then
      draw_text(cr, L.notif_title.layout, L.notif_title.x, L.notif_title.y, t.fg, 1)
      local b = L.notif_button
      local hover = point_in(b, state.pointer.x, state.pointer.y)
      UIKit.draw_button(cr, b, b.layout, t, corner, hover)
      UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.notif_divider_y, t)
    end

    draw_text(cr, L.title.layout, L.title.x, L.title.y, t.fg, 1)
    draw_text(cr, L.subtitle.layout, L.subtitle.x, L.subtitle.y, t.muted, 1)
    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)

    for _, row in ipairs(L.rows) do
      local item = row.item
      local hover = point_in(row, state.pointer.x, state.pointer.y)
      local selected = row.index == state.selected
      local active_row = (hover or selected) and not item.disabled
      if active_row then UIKit.draw_row_highlight(cr, row, t, corner) end
      local alpha = item.disabled and 0.45 or 1
      local text_x = row.x + button_padding
      local text_w = math.max(40, row.toggle.x - gap - text_x)
      local title_layout, _, title_h =
        layout_text(cr, item.title, desc_title, text_w)
      local sub_layout = layout_text(cr, item.subtitle, desc_sub, text_w)
      local title_y = row.y +
        math.floor((row.h - (title_h + tight + L.sub_sample_h)) / 2)
      draw_text(cr, title_layout, text_x, title_y, t.fg, alpha)
      draw_text(cr, sub_layout, text_x, title_y + title_h + tight,
        (item.active and not item.disabled) and t.accent or t.muted, alpha)
      draw_toggle(cr, row.toggle, item.active, alpha)
    end

    if L.error then
      draw_text(cr, L.error.layout, L.error.x, L.error.y, t.urgent, 1)
    end
    return true
  end

  area.on_draw = draw

  local function hit_at(x, y)
    for _, h in ipairs(state.hits) do
      if point_in(h, x, y) then return h end
    end
    return nil
  end

  local function handle_click(x, y)
    if not state.panel or not point_in(state.panel, x, y) then
      finish()
      return true
    end
    local hit = hit_at(x, y)
    if hit and hit.kind == "toggle" then
      toggle_item(hit.item)
    elseif hit and hit.kind == "dismiss" then
      Quick.dismiss_all_notifications()
      refresh_notifications()
      area:queue_draw()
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
      state.selected = math.min(#state.items, state.selected + 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
      state.selected = math.max(0, state.selected - 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Home then
      state.selected = #state.items > 0 and 1 or 0
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_End then
      state.selected = #state.items
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_space or k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      local item = state.items[state.selected]
      if item then toggle_item(item) end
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
