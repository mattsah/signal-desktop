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
local Fade = require("signal.fade")

local M = {}

local ACTIONS = {
  { id = "lock", title = "Lock Screen", subtitle = "Lock the session",
    glyph = "\u{e897}" },
  { id = "suspend", title = "Suspend", subtitle = "Lock and put the computer to sleep",
    glyph = "\u{ef44}" },
  { id = "logout", title = "Log Out", subtitle = "Exit the Signal / Niri session",
    glyph = "\u{e9ba}" },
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
  local gap, tight = m.gap, m.tight

  -- All text uses the interface font size; hierarchy comes from weight/color.
  local desc_title = UIKit.make_desc(t.font, base_font, true)
  local desc_label = UIKit.make_desc(t.font, base_font, true)
  local desc_text = UIKit.make_desc(t.font, base_font, false)
  local desc_sub = UIKit.make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.5 + 0.5))

  local panel_w = UIKit.dropdown_width(m, SW)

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

  -- Backdrop surfaces: compositor-blurred desktop (see the layer-rule for
  -- signal-de-power-backdrop) plus an appearance-matched scrim, one per monitor
  -- so the mask covers every screen and clicking anywhere off the menu closes
  -- it. The scrim matches the shortcut helper and wallpaper selector: white in
  -- light themes, black in dark themes, at the shared 75% opacity.
  local scrim_light = UIKit.luminance(t.bg or "#000000") > 0.5
  local scrim_value = scrim_light and 1.0 or 0.0
  -- Fade the menu + scrim in together (opacity 0 -> 1 like the shortcut helper).
  local fade_alpha = 0
  local backdrops = {}
  do
    local function make_backdrop(monitor)
      local s = UIKit.create_surface({
        title = "Power backdrop",
        namespace = "signal-de-power-backdrop",
        keyboard = false,
        events = { "BUTTON_PRESS" },
        monitor = monitor,
      })
      s.area.on_draw = function(_, cr)
        local alloc = s.area:get_allocation()
        local W, H = alloc.width, alloc.height
        if W <= 0 or H <= 0 then return true end
        cr:save()
        cr:set_operator(cairo.Operator.CLEAR)
        cr:paint()
        cr:restore()
        cr:set_operator(cairo.Operator.OVER)
        cr:set_source_rgba(scrim_value, scrim_value, scrim_value, 0.75 * fade_alpha)
        cr:rectangle(0, 0, W, H)
        cr:fill()
        return true
      end
      s.area.on_button_press_event = function()
        finish()
        return true
      end
      return s
    end
    local display = Gdk.Display.get_default()
    local n = 0
    if display then
      local ok, count = pcall(function() return display:get_n_monitors() end)
      if ok and type(count) == "number" then n = count end
    end
    if n > 0 then
      for i = 0, n - 1 do
        backdrops[#backdrops + 1] = make_backdrop(display:get_monitor(i))
      end
    else
      backdrops[#backdrops + 1] = make_backdrop(nil)
    end
  end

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
      -- Fade every monitor to black before the reboot takes hold.
      local faded, ms = Fade.fade_to_black(log_activate, Fade.standard_ms())
      if faded then Fade.sleep_ms(ms + 80) end
      cmd = U.shell_quote(systemctl) .. " reboot"
    elseif action.id == "shutdown" then
      local faded, ms = Fade.fade_to_black(log_activate, Fade.standard_ms())
      if faded then Fade.sleep_ms(ms + 80) end
      cmd = U.shell_quote(systemctl) .. " poweroff"
    else
      return
    end
    U.spawn_detached(cmd)
    finish()
  end

  local function build_layout(cr)
    local L = { hits = {} }
    local inner_w = panel_w - 2 * padding

    local title_layout, _, title_h = UIKit.layout_text(cr, "Power", desc_label, inner_w)
    local user = os.getenv("USER") or ""
    local host = (GLib.get_host_name and GLib.get_host_name()) or ""
    local status_text = user ~= "" and (user .. (host ~= "" and ("@" .. host) or ""))
      or (host ~= "" and host or "Session")
    local status_layout, _, status_h = UIKit.layout_text(cr, status_text, desc_sub, inner_w)
    local _, sample_h, _, sub_sample_h, row_h =
      UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
    local row_gap = gap
    local row_step = row_h + row_gap
    local total_h = padding + title_h + tight + status_h + gap + gap +
      #ACTIONS * row_h + (#ACTIONS - 1) * row_gap + padding

    -- Centered window (like the launcher/logout), not a right-anchored dropdown.
    local panel_x = math.floor((SW - panel_w) / 2)
    local panel_y = math.floor((SH - total_h) / 2)
    L.x = panel_x
    L.panel_rect = { x = panel_x, y = panel_y, w = panel_w, h = total_h }
    state.panel = L.panel_rect

    local x = panel_x + padding
    local y = panel_y + padding
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h + tight
    L.status = { layout = status_layout, x = x, y = y, h = status_h }
    y = y + status_h + gap
    L.divider_y = y
    y = y + gap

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
    UIKit.draw_divider(cr, L.x, L.x + panel_w - padding, L.divider_y, t)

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

  area.on_draw = function(w, cr)
    if fade_alpha >= 1 then return draw(w, cr) end
    cr:push_group()
    local ret = draw(w, cr)
    cr:pop_group_to_source()
    cr:paint_with_alpha(fade_alpha)
    return ret
  end

  -- Animate the menu + scrim opacity 0 -> 1 over ~150ms (matches the shortcut
  -- helper's fade-in) without fading the desktop to black.
  do
    local start = nil
    area:add_tick_callback(function(widget, frame_clock)
      local now = frame_clock.get_frame_time(frame_clock)
      if not start then start = now end
      local p = math.min(1, (now - start) / 150000)
      fade_alpha = p
      widget:queue_draw()
      for _, b in ipairs(backdrops) do b.area:queue_draw() end
      return p < 1
    end)
  end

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

  for _, backdrop in ipairs(backdrops) do
    UIKit.present(backdrop, {
      realize = false,
      focus = false,
      is_closing = function() return closing end,
      on_idle = function()
        backdrop.area:queue_draw()
      end,
    })
  end
  UIKit.present(surface, {
    realize = false,
    is_closing = function() return closing end,
    on_idle = function()
      area:grab_focus()
      area:queue_draw()
    end,
  })

  Gtk.main()
  if win then
    win:hide()
    win:destroy()
    win = nil
  end
  for _, backdrop in ipairs(backdrops) do
    if backdrop.win then
      backdrop.win:hide()
      backdrop.win:destroy()
    end
  end
end

return M
