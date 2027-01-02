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
local PowerAction = require("signal.power_action")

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
  local primary_monitor = UIKit.primary_monitor()
  local surface = UIKit.create_surface({
    title = "Power",
    namespace = "signal-de-power",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
    monitor = primary_monitor,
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
    Fade.blur_mask_out()
    -- Keep the surface mapped while Niri fades the blur mask (and this panel
    -- with it) out; then quit.
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, Fade.OVERLAY_FADE_MS + 60, function()
      Gtk.main_quit()
      return false
    end)
  end
  UI.on_close(finish)

  -- Transparent input capturers, one per monitor so clicking anywhere off the
  -- menu closes it. The blur + scrim themselves are Niri's central blur-mask
  -- overlay (triggered below), uniform with the shortcut helper and wallpaper
  -- selector.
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
    local primary_geo = nil
    if primary_monitor then
      local ok, geo = pcall(function() return primary_monitor:get_geometry() end)
      if ok and geo then primary_geo = geo end
    end
    if n > 0 then
      for i = 0, n - 1 do
        local mon = display:get_monitor(i)
        local same = false
        if primary_geo then
          local ok, geo = pcall(function() return mon:get_geometry() end)
          same = ok and geo and geo.x == primary_geo.x and geo.y == primary_geo.y
            and geo.width == primary_geo.width and geo.height == primary_geo.height
        end
        -- The main surface already covers the primary output and closes on
        -- outside clicks; other monitors need their own transparent capturer.
        if not same then
          backdrops[#backdrops + 1] = make_backdrop(mon)
        end
      end
    elseif not primary_monitor then
      backdrops[#backdrops + 1] = make_backdrop(nil)
    end
  end

  local function activate(action)
    if not action or closing then return end
    local function log_activate(line)
      local f = io.open(S.LOGS .. "/power.log", "a")
      if f then
        f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. line .. "\n")
        f:close()
      end
    end
    log_activate("action: " .. tostring(action.id))
    local systemctl = U.which("systemctl") or "systemctl"
    if action.id == "reboot" or action.id == "shutdown" then
      -- Fade every monitor to black, then ask systemd without blocking.
      if PowerAction.run(action.id, log_activate, { systemctl = systemctl }) then
        finish()
      end
      return
    end
    local cmd
    if action.id == "lock" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-lock")
    elseif action.id == "logout" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-logout")
    elseif action.id == "suspend" then
      cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-suspend")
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
      UIKit.draw_option_entry(cr, {
        row = row, tight = tight, corner = corner,
        highlight = active,
        pad_x = button_padding, leading_width = icon_col, gap = gap,
        title = action.title, subtitle = action.subtitle,
        title_desc = desc_title, sub_desc = desc_sub,
        sub_sample_h = L.sub_sample_h,
        title_color = t.fg,
        subtitle_color = active and t.accent or t.muted,
        leading = function(_, r, lw, alpha)
          Icons.draw_centered(cr, action.glyph,
            math.floor(r.x + button_padding + lw / 2),
            math.floor(r.y + r.h / 2),
            desc_icon, active and t.accent or t.muted, alpha)
        end,
      }, t)
    end

    return true
  end

  -- The panel sits above the central blur mask and Niri multiplies its layer
  -- alpha by the mask alpha. Start the mask fade only after the panel's first
  -- frame has been drawn and committed, so the panel does not appear already
  -- partway through the mask fade while GTK is still mapping/rendering.
  local mask_started = false
  local mask_scheduled = false
  local function start_mask_after_paint()
    if mask_started or closing then return end
    mask_started = true
    Fade.blur_mask_in()
  end
  local function schedule_mask_after_paint()
    if mask_started or mask_scheduled then return end
    mask_scheduled = true
    GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
      mask_scheduled = false
      start_mask_after_paint()
      return false
    end)
  end

  area.on_draw = function(w, cr)
    local alloc = w:get_allocation()
    if alloc.width <= 0 or alloc.height <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)
    local ok = draw(w, cr)
    schedule_mask_after_paint()
    return ok
  end

  local function hit_at(x, y)
    for _, h in ipairs(state.hits) do
      if UIKit.point_in(h, x, y) then return h end
    end
    return nil
  end

  local function handle_click(x, y)
    if closing then return true end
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
    if closing then return true end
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

  -- Map the off-primary capturers first (they are transparent input-only
  -- surfaces), then present the main panel. Its first draw starts the mask
  -- fade so both the panel and blur mask begin from zero together.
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
