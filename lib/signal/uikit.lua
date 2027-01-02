-- Shared Cairo/Pango + layer-shell UI toolkit for Signal's custom GUIs.
-- All visual sizes derive from ~/.config/signal-de/theme.conf (Spacing, Padding, Rounding).
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local Pango = lgi.require("Pango", "1.0")
local PangoCairo = lgi.require("PangoCairo", "1.0")
local GtkLayerShell = lgi.require("GtkLayerShell", "0.1")

local UI = require("signal.ui")
local U = require("signal.util")

local M = {}

M.TRANSPARENT_CSS = "window { background-color: transparent; background-image: none; }\n"

-- Let the first mapped frame paint before running backend queries. Dropdowns
-- use this so opening a menu never waits on nmcli, bluetoothctl, pactl or the
-- calendar bridge before appearing.
M.DEFER_AFTER_PRESENT_MS = 16

function M.after_present(fn, delay_ms)
  return GLib.timeout_add(GLib.PRIORITY_DEFAULT,
    delay_ms or M.DEFER_AFTER_PRESENT_MS, function()
      fn()
      return false
    end)
end

-- ---------------------------------------------------------------------------
-- Colors, geometry and text
-- ---------------------------------------------------------------------------

function M.hex_rgb(hex)
  return tonumber(hex:sub(2, 3), 16) / 255,
         tonumber(hex:sub(4, 5), 16) / 255,
         tonumber(hex:sub(6, 7), 16) / 255
end

-- WCAG relative luminance of a "#rrggbb" colour (0..1); > 0.5 is "light".
function M.luminance(hex)
  local r, g, b = M.hex_rgb(hex)
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
end

function M.set_color(cr, hex, alpha)
  local r, g, b = M.hex_rgb(hex)
  cr:set_source_rgba(r, g, b, alpha or 1)
end

function M.rounded_rect(cr, x, y, w, h, r)
  r = math.max(0, math.min(r, w / 2, h / 2))
  cr:new_sub_path()
  if r <= 0 then
    cr:rectangle(x, y, w, h)
    return
  end
  cr:arc(x + w - r, y + r, r, -math.pi / 2, 0)
  cr:arc(x + w - r, y + h - r, r, 0, math.pi / 2)
  cr:arc(x + r, y + h - r, r, math.pi / 2, math.pi)
  cr:arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
  cr:close_path()
end

function M.top_rounded_rect(cr, x, y, w, h, r)
  r = math.max(0, math.min(r, w / 2, h))
  cr:new_sub_path()
  if r <= 0 then
    cr:rectangle(x, y, w, h)
    return
  end
  cr:move_to(x, y + h)
  cr:line_to(x, y + r)
  cr:arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
  cr:line_to(x + w - r, y)
  cr:arc(x + w - r, y + r, r, -math.pi / 2, 0)
  cr:line_to(x + w, y + h)
  cr:close_path()
end

function M.point_in(r, x, y)
  return r and x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h
end

M.trim = U.trim

function M.make_desc(family, size_pt, bold)
  local d = Pango.FontDescription()
  d:set_family(family)
  d:set_size(math.floor(size_pt * Pango.SCALE + 0.5))
  if bold then d:set_weight(Pango.Weight.BOLD) end
  return d
end

function M.layout_text(cr, text, desc, max_w, ellipsize)
  local layout = PangoCairo.create_layout(cr)
  layout:set_font_description(desc)
  layout:set_text(text or "", -1)
  if max_w and max_w > 0 then
    layout:set_width(math.floor(max_w * Pango.SCALE), -1)
    layout:set_ellipsize(ellipsize or Pango.EllipsizeMode.END)
  end
  local w, h = layout:get_pixel_size()
  return layout, w, h
end

function M.draw_text(cr, layout, x, y, hex, alpha)
  M.set_color(cr, hex, alpha)
  cr:move_to(x, y)
  PangoCairo.show_layout(cr, layout)
end

-- ---------------------------------------------------------------------------
-- Layout metrics and reusable chrome
-- ---------------------------------------------------------------------------

function M.metrics(t)
  local spacing = tonumber(t.spacing) or 10
  local base_padding = tonumber(t.padding) or 10
  return {
    spacing = spacing,
    base_padding = base_padding,
    padding = math.floor(base_padding * 2 + 0.5),
    button_padding = math.floor(base_padding * 1.5 + 0.5),
    button_padding_v = math.floor(base_padding * 0.75 + 0.5),
    corner = tonumber(t.corner_radius) or 5,
    base_font = tonumber(t.font_size) or 12,
    gap = math.max(1, spacing),
    tight = math.max(1, math.floor(spacing / 4 + 0.5)),
    bar_h = math.max(1, math.floor(tonumber(t.bar_height) or 36)),
  }
end

-- Geometry for right-aligned dropdown panels below the Waybar strip.
function M.dropdown_geometry(m, SW, SH, panel_w)
  -- Right edge aligns with the bar's right content edge / rightmost button.
  local x = SW - panel_w - m.gap
  local top = m.bar_h + m.gap
  local max_h = math.max(180, SH - top - (m.padding + m.gap))
  return x, top, max_h
end

-- Shared width for the right-anchored floating dropdown panels (Wi-Fi,
-- Bluetooth, media, battery, power, quick settings, calendar); see
-- signal.ui.dropdown_width for the formula and min/max bounds.
function M.dropdown_width(m, SW)
  return UI.dropdown_width(m.base_font, SW)
end

function M.draw_panel(cr, x, y, w, h, corner, t, fill_hex)
  cr:new_path()
  M.rounded_rect(cr, x, y, w, h, corner)
  M.set_color(cr, fill_hex or t.surface, 1)
  cr:fill_preserve()
  cr:set_line_width(1)
  M.set_color(cr, t.border, 1)
  cr:stroke()
end

function M.draw_divider(cr, x1, x2, y, t, alpha)
  M.set_color(cr, t.border, alpha or 0.6)
  cr:set_line_width(1)
  cr:move_to(x1, y + 0.5)
  cr:line_to(x2, y + 0.5)
  cr:stroke()
end

-- Draw a secondary surface button: a rounded rect with a subtle surface
-- background that lights up with an accent border + text on hover. This is the
-- single component behind the Wi-Fi/bluetooth/calendar "Advanced…" buttons and
-- the quick settings actions, so every secondary button stays consistent.
function M.draw_button(cr, rect, layout, t, corner, hover)
  cr:new_path()
  M.rounded_rect(cr, rect.x, rect.y, rect.w, rect.h, corner)
  M.set_color(cr, hover and t.surface or t.surface_alt, 1)
  cr:fill_preserve()
  cr:set_line_width(1)
  M.set_color(cr, hover and t.accent or t.border, 1)
  cr:stroke()
  local lw, lh = layout:get_pixel_size()
  M.draw_text(cr, layout,
    math.floor(rect.x + (rect.w - lw) / 2),
    math.floor(rect.y + (rect.h - lh) / 2),
    hover and t.accent or t.fg, 1)
end

function M.draw_row_highlight(cr, row, t, corner)
  cr:new_path()
  M.rounded_rect(cr, row.x, row.y, row.w, row.h, math.max(2, corner / 2))
  M.set_color(cr, t.surface_alt, 1)
  cr:fill_preserve()
  cr:set_line_width(1)
  M.set_color(cr, t.accent, 1)
  cr:stroke()
end

function M.measure_row(cr, desc_text, desc_sub, tight, row_pad_y)
  local sample_layout, _, sample_h = M.layout_text(cr, "Ag", desc_text)
  local sub_layout, _, sub_h = M.layout_text(cr, "Ag", desc_sub)
  local row_h = sample_h + tight + sub_h + 2 * row_pad_y
  return sample_layout, sample_h, sub_layout, sub_h, row_h
end

-- Shared toggle-switch geometry and drawing (Cairo dropdowns and Settings).
function M.toggle_size(base_font, spacing)
  local px = (tonumber(base_font) or 12) * 96 / 72
  local sw_h = math.max(18, math.floor(px * 1.55 + 0.5))
  local sw_w = math.max(34, math.floor(sw_h * 1.85))
  local knob_r = math.max(3, sw_h / 2 - math.max(2,
    math.floor((tonumber(spacing) or 10) / 5 + 0.5)))
  return sw_h, sw_w, knob_r
end

function M.draw_toggle(cr, toggle, active, t, opts)
  opts = opts or {}
  local alpha = opts.alpha or 1
  local hover = opts.hover == true
  local highlight = opts.highlight_hover ~= false
  local accented = active or (highlight and hover)
  cr:new_path()
  M.rounded_rect(cr, toggle.x, toggle.y, toggle.w, toggle.h, toggle.h / 2)
  M.set_color(cr, accented and t.accent or t.surface_alt, alpha)
  cr:fill_preserve()
  cr:set_line_width(1)
  M.set_color(cr, accented and t.accent or t.border, alpha)
  cr:stroke()
  local knob_r = opts.knob_r or math.max(3,
    toggle.h / 2 - math.max(2, math.floor((opts.spacing or 10) / 5 + 0.5)))
  local knob_x = active and (toggle.x + toggle.w - toggle.h / 2)
    or (toggle.x + toggle.h / 2)
  cr:new_path()
  cr:arc(knob_x, toggle.y + toggle.h / 2, knob_r, 0, 2 * math.pi)
  M.set_color(cr, active and t.accent_fg or t.muted, alpha)
  cr:fill()
end

-- Shared option/entry row renderer for the Cairo dropdowns. Callers may draw
-- leading icons and trailing controls through callbacks while typography,
-- highlight, and layout stay identical across Wi-Fi, Bluetooth, media, quick
-- settings, power, and notification surfaces.
function M.draw_option_entry(cr, opts, t)
  opts = opts or {}
  local row = opts.row
  local tight = opts.tight or 1
  local alpha = opts.alpha or 1
  if opts.highlight then
    M.draw_row_highlight(cr, row, t, opts.corner or 5)
  end
  local leading_w = opts.leading_width or 0
  if opts.leading then opts.leading(cr, row, leading_w, alpha) end
  local pad_x = opts.pad_x or 0
  local gap = opts.gap or 0
  local text_x = opts.text_x or (row.x + pad_x + leading_w +
    (leading_w > 0 and gap or 0))
  local trailing_reserve = opts.trailing_reserve or 0
  local right_x = opts.right_x or (row.x + row.w - pad_x - trailing_reserve -
    (trailing_reserve > 0 and gap or 0))
  local text_w = opts.text_w or math.max(40, right_x - text_x)
  local title_layout, _, title_h =
    M.layout_text(cr, opts.title or "", opts.title_desc, text_w)
  local sub_layout, sub_h = nil, opts.sub_sample_h
  if opts.subtitle ~= nil and opts.subtitle ~= "" then
    local layout, _, sh = M.layout_text(cr, opts.subtitle, opts.sub_desc, text_w)
    sub_layout = layout
    sub_h = sub_h or sh
  end
  local total_h = title_h + (sub_layout and (tight + (sub_sample_h or sub_h or 0)) or 0)
  local title_y = opts.center_single
    and (row.y + math.floor((row.h - title_h) / 2))
    or (row.y + math.floor((row.h - total_h) / 2))
  M.draw_text(cr, title_layout, text_x, title_y,
    opts.title_color or t.fg, alpha * (opts.title_alpha or 1))
  if sub_layout then
    M.draw_text(cr, sub_layout, text_x, title_y + title_h + tight,
      opts.subtitle_color or t.muted, alpha)
  end
  local info = {
    text_x = text_x, text_w = text_w, right_x = right_x,
    title_layout = title_layout, title_y = title_y, title_h = title_h,
    sub_layout = sub_layout, sub_h = sub_h or 0,
  }
  if opts.trailing then opts.trailing(cr, info, alpha) end
  return info
end

function M.draw_scrollbar(cr, sb, t, scroll, max_scroll, visible_count, total_count)
  local track_h = sb.h
  local thumb_h = math.max(18, math.floor(track_h * visible_count / total_count))
  local thumb_y = sb.y + math.floor((track_h - thumb_h) * scroll / max_scroll)
  cr:new_path()
  M.rounded_rect(cr, sb.x, sb.y, sb.w, track_h, sb.w / 2)
  M.set_color(cr, t.border, 0.35)
  cr:fill()
  cr:new_path()
  M.rounded_rect(cr, sb.x, thumb_y, sb.w, thumb_h, sb.w / 2)
  M.set_color(cr, t.accent, 0.85)
  cr:fill()
end

-- ---------------------------------------------------------------------------
-- GTK layer-shell overlay surface setup
-- ---------------------------------------------------------------------------

function M.init_app(prgname, app_name)
  Gtk.init(nil, nil)
  if prgname then GLib.set_prgname(prgname) end
  if app_name then GLib.set_application_name(app_name) end
end

function M.add_css(screen, css)
  local provider = Gtk.CssProvider()
  pcall(function() provider:load_from_data(css, #css) end)
  if Gtk.STYLE_PROVIDER_PRIORITY_USER then
    Gtk.StyleContext.add_provider_for_screen(screen, provider, Gtk.STYLE_PROVIDER_PRIORITY_USER)
  else
    Gtk.StyleContext.add_provider_for_screen(screen, provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
  end
  return provider
end

-- Resolve the primary output's GdkMonitor (matching Niri's configured primary
-- by monitor model, falling back to the first monitor).
function M.primary_monitor()
  local display = Gdk.Display.get_default()
  if not display then return nil end
  local ok_n, n = pcall(function() return display:get_n_monitors() end)
  if not ok_n or type(n) ~= "number" or n <= 0 then return nil end
  local ok_disp, Display = pcall(require, "signal.display")
  local primary = (ok_disp and Display) and
    Display.primary_output(nil, { cached = true }) or nil
  local model = primary and primary.model
  if model and model ~= "" then
    for i = 0, n - 1 do
      local mon = display:get_monitor(i)
      local ok_m, got = pcall(function() return mon:get_model() end)
      if ok_m and got == model then return mon end
    end
  end
  return display:get_monitor(0)
end

-- Create a transparent full-screen layer-shell window with a drawing area.
-- opts: title, namespace, layer, keyboard, css, screen, attach, can_focus,
--       events (list of EventMask base names such as "BUTTON_RELEASE").
function M.create_surface(opts)
  opts = opts or {}
  local screen = opts.screen or Gdk.Screen.get_default()
  if opts.css ~= false then M.add_css(screen, opts.css or M.TRANSPARENT_CSS) end

  local win = Gtk.Window({ title = opts.title or "Signal", type = Gtk.WindowType.TOPLEVEL })
  win:set_decorated(false)
  win:set_app_paintable(true)
  local visual = screen:get_rgba_visual()
  if visual then win:set_visual(visual) end

  GtkLayerShell.init_for_window(win)
  GtkLayerShell.set_namespace(win, opts.namespace or "signal-ui")
  local layer = GtkLayerShell.Layer[opts.layer or "OVERLAY"] or GtkLayerShell.Layer.OVERLAY
  GtkLayerShell.set_layer(win, layer)
  if opts.monitor then
    pcall(function() GtkLayerShell.set_monitor(win, opts.monitor) end)
  end
  for _, edge in ipairs({
    GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT,
    GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM,
  }) do
    GtkLayerShell.set_anchor(win, edge, true)
  end
  local keyboard = opts.keyboard ~= false
  GtkLayerShell.set_keyboard_mode(win,
    keyboard and GtkLayerShell.KeyboardMode.EXCLUSIVE or GtkLayerShell.KeyboardMode.NONE)
  GtkLayerShell.set_exclusive_zone(win, -1)

  local area = Gtk.DrawingArea()
  area:set_hexpand(true)
  area:set_vexpand(true)
  if opts.can_focus ~= false then area:set_can_focus(true) end
  local events = opts.events
  if events == nil then
    events = { "BUTTON_PRESS", "POINTER_MOTION", "SCROLL", "SMOOTH_SCROLL", "KEY_PRESS" }
  end
  for _, name in ipairs(events) do
    local mask = Gdk.EventMask[name:gsub("_MASK$", "") .. "_MASK"]
    if mask then pcall(function() area:add_events(mask) end) end
  end
  if opts.attach ~= false then win:add(area) end

  local SW = math.max(640, screen:get_width())
  local SH = math.max(480, screen:get_height())
  local used_monitor_geo = false
  if opts.monitor then
    local ok_g, geo = pcall(function() return opts.monitor:get_geometry() end)
    if ok_g and geo and (geo.width or 0) > 0 and (geo.height or 0) > 0 then
      SW = math.max(640, geo.width)
      SH = math.max(480, geo.height)
      used_monitor_geo = true
    end
  end
  -- Size right-anchored dropdowns against Signal's primary output (the Waybar
  -- host) rather than GDK's primary monitor or the virtual screen, so the panel
  -- lands at the upper-right of the monitor the bar is on.
  if not used_monitor_geo then
    local ok_disp, Display = pcall(require, "signal.display")
    if ok_disp and Display then
      local primary = Display.primary_output(nil, { cached = true })
      if primary then
        local lw, lh = Display.logical_size(primary)
        if lw and lh then
          SW = math.max(640, math.floor(lw + 0.5))
          SH = math.max(480, math.floor(lh + 0.5))
        end
      end
    end
  end
  return { win = win, area = area, screen = screen, SW = SW, SH = SH }
end

-- Show the surface, optionally excluding the Waybar strip from its input
-- region so another Waybar module can be clicked in one click, then focus it.
function M.present(surface, opts)
  opts = opts or {}
  local win, area = surface.win, surface.area
  if opts.before_show then opts.before_show(surface) end
  if opts.focus ~= false then
    if win.set_focus then win:set_focus(area) end
    area:grab_focus()
  end
  win:show_all()
  if opts.realize ~= false then win:realize() end
  if opts.exclude_top and opts.bar_h then
    UI.exclude_top_strip(win, cairo, surface.SW, surface.SH, opts.bar_h)
  end
  GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
    if opts.is_closing and opts.is_closing() then return false end
    if opts.on_idle then
      opts.on_idle(surface)
    else
      area:grab_focus()
      area:queue_draw()
    end
    return false
  end)
end

return M
