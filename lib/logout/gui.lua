-- Signal logout confirmation overlay: 30-second auto-logout countdown with
-- an immediate Log Out button and Escape/Cancel. Styled from ~/.config/signal-de/theme.conf with
-- Cairo/Pango like the launcher and media dropdown.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local S = require("signal")
local T = require("signal.theme")
local UI = require("signal.ui")
local UIKit = require("signal.uikit")

local M = {}

local COUNTDOWN_SECONDS = 30

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text
local point_in = UIKit.point_in

function M.run()
  UIKit.init_app("signal-de-logout", "Log Out")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Log Out",
    namespace = "signal-de-logout",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local base_padding = m.base_padding
  local padding, button_padding = m.padding, m.button_padding
  local button_padding_v, corner = m.button_padding_v, m.corner
  local base_font, gap = m.base_font, m.gap

  -- All text uses the interface font size; hierarchy comes from weight/color.
  local desc_title = make_desc(t.font, base_font, true)
  local desc_body = make_desc(t.font, base_font, false)
  local desc_button = make_desc(t.font, base_font, true)

  local panel_w = math.max(340, math.min(480, math.floor(SW * 0.22)))

  local state = {
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    focus = "logout",
  }


  local closing = false
  local result = false
  local start = GLib.get_monotonic_time() / 1000000

  local function finish(do_logout)
    if closing then return end
    closing = true
    result = do_logout == true
    Gtk.main_quit()
  end
  UI.on_close(function() finish(false) end)

  local function remaining_seconds()
    local rem = COUNTDOWN_SECONDS - (GLib.get_monotonic_time() / 1000000 - start)
    if rem < 0 then rem = 0 end
    return rem
  end

  local function build_layout(cr)
    local L = { hits = {} }
    local inner_w = panel_w - 2 * padding
    local query = ""

    local title_layout, _, title_h = layout_text(cr, "Log Out", desc_title, inner_w)
    local rem = remaining_seconds()
    local secs = math.ceil(rem)
    local body_text = secs > 0
      and string.format("Logging out automatically in %d second%s", secs, secs == 1 and "" or "s")
      or "Logging out…"
    local body_layout, _, body_h = layout_text(cr, body_text, desc_body, inner_w)

    local btn_h = math.max(30, math.floor(button_padding_v * 2 + base_font * 96 / 72 * 1.25))
    local btn_min_w = math.max(96, math.floor(button_padding * 4))
    local cancel_layout, cancel_w, _ = layout_text(cr, "Cancel", desc_button)
    local logout_layout, logout_w, _ = layout_text(cr, "Log Out", desc_button)
    local cancel_btn_w = math.max(btn_min_w, cancel_w + 2 * button_padding)
    local logout_btn_w = math.max(btn_min_w, logout_w + 2 * button_padding)
    local btn_gap = gap
    local buttons_w = cancel_btn_w + btn_gap + logout_btn_w
    if buttons_w > inner_w then
      local shrink = math.max(0, (buttons_w - inner_w) / 2)
      cancel_btn_w = cancel_btn_w - shrink
      logout_btn_w = logout_btn_w - shrink
      buttons_w = inner_w
    end

    local progress_h = math.max(4, math.floor(base_padding * 0.5 + 0.5))
    local total_h = padding + title_h + gap + body_h + gap +
      progress_h + gap + btn_h + padding

    local panel_x = math.floor((SW - panel_w) / 2)
    local panel_y = math.floor((SH - total_h) / 2)
    L.panel_rect = { x = panel_x, y = panel_y, w = panel_w, h = total_h }

    local x = panel_x + padding
    local y = panel_y + padding
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h + gap
    L.body = { layout = body_layout, x = x, y = y, h = body_h }
    y = y + body_h + gap
    L.progress = {
      x = x, y = y, w = inner_w, h = progress_h,
      frac = COUNTDOWN_SECONDS > 0 and rem / COUNTDOWN_SECONDS or 0,
    }
    y = y + progress_h + gap

    local bx = panel_x + math.floor((panel_w - buttons_w) / 2)
    local cancel_rect = {
      x = bx, y = y, w = math.floor(cancel_btn_w + 0.5), h = btn_h,
      kind = "button", id = "cancel", layout = cancel_layout,
    }
    local logout_rect = {
      x = bx + math.floor(cancel_btn_w + 0.5) + btn_gap, y = y,
      w = math.floor(logout_btn_w + 0.5), h = btn_h,
      kind = "button", id = "logout", layout = logout_layout,
    }
    L.hits = { cancel_rect, logout_rect }
    L.buttons = { cancel_rect, logout_rect }
    state.panel = L.panel_rect
    state.hits = L.hits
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

    -- Dimmed backdrop.
    cr:set_source_rgba(0, 0, 0, 0.42)
    cr:rectangle(0, 0, alloc.width, alloc.height)
    cr:fill()

    local L = build_layout(cr)

    UIKit.draw_panel(cr, L.panel_rect.x, L.panel_rect.y, L.panel_rect.w,
      L.panel_rect.h, corner, t)

    draw_text(cr, L.title.layout, L.title.x, L.title.y, t.accent, 1)
    draw_text(cr, L.body.layout, L.body.x, L.body.y, t.fg, 1)

    -- Countdown progress bar.
    local pr = L.progress
    cr:new_path()
    rounded_rect(cr, pr.x, pr.y, pr.w, pr.h, math.floor(pr.h / 2 + 0.5))
    set_color(cr, t.surface_alt, 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, t.border, 1)
    cr:stroke()
    local fill_w = math.max(0, pr.w * math.max(0, math.min(1, pr.frac)))
    if fill_w > 0.5 then
      cr:new_path()
      rounded_rect(cr, pr.x, pr.y, fill_w, pr.h, math.floor(pr.h / 2 + 0.5))
      set_color(cr, t.accent, 1)
      cr:fill()
    end

    for _, b in ipairs(L.buttons) do
      local hover = point_in(b, state.pointer.x, state.pointer.y)
      local focused = state.focus == b.id
      local primary = b.id == "logout"
      cr:new_path()
      rounded_rect(cr, b.x, b.y, b.w, b.h, corner)
      if primary then
        set_color(cr, hover and t.accent or t.surface_alt, 1)
        cr:fill_preserve()
        if hover or focused then
          cr:set_line_width(focused and 2 or 1)
          set_color(cr, t.accent, 1)
        else
          cr:set_line_width(1)
          set_color(cr, t.border, 1)
        end
        cr:stroke()
        if hover then
          set_color(cr, t.accent, 1)
          cr:fill_preserve()
          cr:set_line_width(focused and 2 or 1)
          set_color(cr, t.accent, 1)
          cr:stroke()
        end
      else
        set_color(cr, hover and t.surface or t.surface_alt, 1)
        cr:fill_preserve()
        cr:set_line_width(focused and 2 or 1)
        set_color(cr, (hover or focused) and t.accent or t.border, 1)
        cr:stroke()
      end
      local lw, lh = b.layout:get_pixel_size()
      local tx = math.floor(b.x + (b.w - lw) / 2)
      local ty = math.floor(b.y + (b.h - lh) / 2)
      if primary and hover then
        draw_text(cr, b.layout, tx, ty, t.accent_fg, 1)
      else
        draw_text(cr, b.layout, tx, ty, primary and t.fg or t.fg, 1)
      end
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

  area.on_button_press_event = function(_, event)
    area:grab_focus()
    state.pointer.x, state.pointer.y = event.x, event.y
    local hit = hit_at(event.x, event.y)
    if hit then
      finish(hit.id == "logout")
    elseif state.panel and not point_in(state.panel, event.x, event.y) then
      finish(false)
    end
    return true
  end

  area.on_motion_notify_event = function(_, event)
    state.pointer.x, state.pointer.y = event.x, event.y
    area:queue_draw()
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape then
      finish(false)
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter or k == Gdk.KEY_space then
      finish(state.focus == "logout")
      return true
    elseif k == Gdk.KEY_Tab or k == Gdk.KEY_ISO_Left_Tab or
           k == Gdk.KEY_Left or k == Gdk.KEY_Right then
      state.focus = state.focus == "logout" and "cancel" or "logout"
      area:queue_draw()
      return true
    end
    return false
  end

  area.on_key_press_event = function(_, event) return handle_key(event) end
  win.on_key_press_event = function(_, event) return handle_key(event) end

  UIKit.present(surface, {
    is_closing = function() return closing end,
  })

  -- Update the countdown smoothly; auto-logout at zero.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 100, function()
    if closing then return false end
    if remaining_seconds() <= 0 then
      finish(true)
      return false
    end
    area:queue_draw()
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
  return result
end

return M
