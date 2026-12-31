-- Floating battery dropdown opened from the Waybar battery indicator.
-- Shows aggregate status plus per-battery rows (useful on multi-battery laptops).
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")

local S = require("signal")
local T = require("signal.theme")
local B = require("signal.battery")
local WaybarBattery = require("cli.waybar_battery")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text

function M.run()
  UIKit.init_app("signal-de-battery", "Battery")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Battery",
    namespace = "signal-de-battery",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local padding, button_padding = m.padding, m.button_padding
  local corner, base_font = m.corner, m.base_font
  local gap, tight, bar_h = m.gap, m.tight, m.bar_h

  local desc_title = make_desc(t.font, base_font, true)
  local desc_label = make_desc(t.font, base_font, true)
  local desc_text = make_desc(t.font, base_font, false)
  local desc_sub = make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.35 + 0.5))

  local panel_w = UIKit.dropdown_width(m, SW)
  local panel_x, panel_top = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    batteries = {},
    summary = nil,
    panel = nil,
  }

  local function refresh()
    state.batteries = B.batteries()
    state.summary = B.summary(state.batteries)
  end
  refresh()

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function eta_text(summary)
    local eta = B.format_duration(summary.eta_seconds)
    if summary.charging then
      return eta and (eta .. " until full") or "estimating time to full"
    elseif summary.discharging then
      return eta and (eta .. " remaining") or "estimating time remaining"
    end
    return nil
  end

  local function battery_detail(battery)
    local text
    if battery.charging then
      text = "Charging"
    elseif battery.discharging then
      text = "Discharging"
    elseif battery.charged then
      text = "Full"
      if battery.health and battery.health < 100 then
        text = text .. " · " .. tostring(battery.health) .. "% health"
      end
    else
      text = B.status_text(battery.status)
    end
    local eta = eta_text(battery)
    if eta then text = text .. " · " .. eta end
    return text
  end

  local function build_layout(cr)
    local L = { hits = {}, x = panel_x }
    local inner_w = panel_w - 2 * padding
    local x = panel_x + padding
    local y = panel_top + padding

    local title_layout, _, title_h = layout_text(cr, "Battery", desc_label, inner_w)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h + tight

    local summary = state.summary
    local subtitle
    if not summary then
      subtitle = "No battery detected"
    else
      local parts = { tostring(summary.capacity) .. "%" }
      if #state.batteries > 1 then
        parts[#parts + 1] = tostring(#state.batteries) .. " batteries"
      end
      local status = tostring(summary.status or ""):lower()
      if summary.charging then
        local eta = eta_text(summary)
        parts[#parts + 1] = "Charging" .. (eta and (" · " .. eta) or "")
      elseif summary.discharging then
        local eta = eta_text(summary)
        parts[#parts + 1] = "On battery" .. (eta and (" · " .. eta) or "")
      elseif summary.charged then
        -- Full or "not charging" at the charge limit: show Full and, when the
        -- battery has worn below design capacity, its health.
        local label = "Full"
        if summary.health and summary.health < 100 then
          label = label .. " · " .. tostring(summary.health) .. "% health"
        end
        parts[#parts + 1] = label
      else
        parts[#parts + 1] = B.status_text(summary.status)
      end
      subtitle = table.concat(parts, " · ")
    end
    local sub_layout, _, sub_h = layout_text(cr, subtitle, desc_sub, inner_w)
    L.subtitle = { layout = sub_layout, x = x, y = y, h = sub_h }
    y = y + sub_h + gap

    L.divider_y = y
    y = y + gap

    local _, sample_h, _, sub_sample_h, row_h =
      UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
    local row_step = row_h + gap
    L.sample_h = sample_h
    L.sub_sample_h = sub_sample_h
    L.rows = {}
    for i, battery in ipairs(state.batteries) do
      L.rows[#L.rows + 1] = {
        battery = battery,
        x = x, y = y + (i - 1) * row_step, w = inner_w, h = row_h,
        kind = "battery", index = i,
      }
    end
    if #L.rows > 0 then
      y = y + #L.rows * row_step - gap
    end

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

    UIKit.draw_panel(cr, L.x, L.panel_rect.y, L.panel_rect.w, L.panel_rect.h, corner, t)
    draw_text(cr, L.title.layout, L.title.x, L.title.y, t.fg, 1)
    draw_text(cr, L.subtitle.layout, L.subtitle.x, L.subtitle.y, t.muted, 1)
    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)

    local icon_col = math.max(L.sample_h, button_padding)
    for _, row in ipairs(L.rows) do
      local battery = row.battery
      local glyph = WaybarBattery.icon(battery)
      local accent = battery.charging or battery.discharging
      Icons.draw_centered(cr, glyph,
        math.floor(row.x + button_padding + icon_col / 2),
        math.floor(row.y + row.h / 2),
        desc_icon, battery.charging and t.accent or
          (battery.discharging and battery.capacity <= 15 and t.urgent or t.muted), 1)

      local pct_text = tostring(battery.capacity) .. "%"
      local pct_layout, pct_w, pct_h = layout_text(cr, pct_text, desc_title)
      local text_x = row.x + button_padding + icon_col + gap
      local right_x = row.x + row.w - button_padding
      local text_w = math.max(40, right_x - pct_w - gap - text_x)
      local title = battery.display_name ~= "" and battery.display_name or battery.name
      if #state.batteries > 1 and battery.model_name ~= "" and
         battery.display_name ~= battery.name then
        title = battery.name .. " · " .. battery.display_name
      end
      local title_layout, _, title_h = layout_text(cr, title, desc_title, text_w)
      local detail_layout = layout_text(cr, battery_detail(battery), desc_sub, text_w)
      local title_y = row.y +
        math.floor((row.h - (title_h + tight + L.sub_sample_h)) / 2)
      draw_text(cr, title_layout, text_x, title_y, t.fg, 1)
      draw_text(cr, detail_layout, text_x, title_y + title_h + tight,
        battery.charging and t.accent or t.muted, 1)
      draw_text(cr, pct_layout, right_x - pct_w,
        math.floor(row.y + (row.h - pct_h) / 2),
        battery.charging and t.accent or t.fg, 1)
    end
    return true
  end

  area.on_draw = draw

  area.on_button_press_event = function(_, event)
    if not state.panel or not UIKit.point_in(state.panel, event.x, event.y) then
      finish()
    end
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      finish()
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

  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 2000, function()
    if closing then return false end
    refresh()
    area:queue_draw()
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
end

return M
