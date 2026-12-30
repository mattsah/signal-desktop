-- Floating Bluetooth dropdown opened from the Waybar Bluetooth icon.
-- Uses BlueZ via bluetoothctl; visuals are Cairo/Pango from ~/.config/signal-de/theme.conf.
-- The dropdown keeps only critical controls (power, status, device list with
-- connect/disconnect icons); advanced device management lives in Settings → Bluetooth.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local B = require("signal.bluetooth")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text
local point_in = UIKit.point_in

local DEVICE_GLYPHS = {
  ["audio-headset"] = "\u{e310}", ["audio-headphones"] = "\u{e310}",
  ["audio-card"] = "\u{e32d}", ["audio-speakers"] = "\u{e32d}",
  ["phone"] = "\u{e32c}", ["input-keyboard"] = "\u{e312}",
  ["input-mouse"] = "\u{e323}", ["input-gaming"] = "\u{e30f}",
  ["computer"] = "\u{e30a}", ["printer"] = "\u{e8ad}",
  ["camera-photo"] = "\u{e412}", ["input-tablet"] = "\u{e331}",
  ["multimedia-player"] = "\u{e405}", ["video-display"] = "\u{e333}",
  ["network-wired"] = "\u{e8be}",
}

function M.run()
  UIKit.init_app("signal-de-bluetooth", "Bluetooth")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Bluetooth",
    namespace = "signal-de-bluetooth",
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local spacing = m.spacing
  local padding, button_padding = m.padding, m.button_padding
  local button_padding_v = m.button_padding_v
  local corner, base_font = m.corner, m.base_font
  local gap, tight, bar_h = m.gap, m.tight, m.bar_h

  -- All text uses the interface font size; hierarchy comes from weight/color.
  local desc_title = make_desc(t.font, base_font, true)
  local desc_label = make_desc(t.font, base_font, true)
  local desc_text = make_desc(t.font, base_font, false)
  local desc_sub = make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.5 + 0.5))
  local desc_icon_small = Icons.desc(math.floor(base_font * 96 / 72 * 1.2 + 0.5))

  local panel_w = math.min(520, math.max(380, math.floor(SW * 0.18)))
  local panel_x, panel_top, max_panel_h = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    status = {
      available = B.available(), controller = false, powered = false,
      discovering = false, alias = "", address = "",
      connected_count = 0, connected_name = "",
    },
    devices = {},
    selected = 0, -- 0 = no device selected (details stay hidden)
    scroll = 0,
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    mode = "list", -- list | connecting
    connecting_name = nil,
    connecting_verb = "Connecting to",
    error = "",
    job = nil,
  }

  local function refresh_devices(preferred_addr)
    local old_addr = state.devices[state.selected] and
      state.devices[state.selected].address
    local list, st = B.devices()
    state.status = st
    state.devices = list
    local target_addr = preferred_addr or old_addr
    if #list == 0 then
      state.selected = 0
      state.scroll = 0
    elseif target_addr then
      local found = false
      for i, d in ipairs(list) do
        if d.address == target_addr then state.selected = i; found = true; break end
      end
      if not found then state.selected = 0 end
    elseif state.selected > #list then
      state.selected = 0
    end
    if state.selected == 0 then state.scroll = 0 end
    state.scroll = math.max(0, state.scroll)
  end

  local function refresh_status()
    state.status = B.status()
  end

  refresh_devices()
  if state.status.powered then pcall(B.start_scan, 6) end


  local closing = false
  local function finish()
    if closing then return end
    closing = true
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function open_advanced_bluetooth()
    local cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " " .. U.shell_quote("bluetooth")
    U.spawn_detached(cmd)
  end

  local function start_job(device, kind)
    if not device or state.job then return end
    U.mkdir(S.LOGS)
    local log = S.LOGS .. "/bluetooth-" .. kind .. ".log"
    local status_file = S.LOGS .. "/bluetooth-" .. kind .. ".status"
    os.remove(status_file)
    local cmd = kind == "pair" and B.pair_command(device.address)
      or B.connect_command(device.address)
    U.spawn(cmd, log, status_file)
    state.job = { status = status_file, log = log, device = device, kind = kind }
    state.error = ""
    state.mode = "connecting"
    state.connecting_name = device.name
    state.connecting_verb = kind == "pair" and "Pairing with" or "Connecting to"
    area:queue_draw()
  end

  local function activate_device(device)
    if not device or state.job then return end
    state.error = ""
    if device.connected then
      local ok, err = B.disconnect(device.address)
      if not ok then state.error = "Could not disconnect: " .. tostring(err) end
      refresh_devices(device.address)
      area:queue_draw()
    elseif device.paired then
      start_job(device, "connect")
    else
      start_job(device, "pair")
    end
  end

  local function clamp_scroll(visible_count)
    local n = #state.devices
    if n == 0 then
      state.scroll = 0
      return
    end
    if state.selected < state.scroll + 1 then
      state.scroll = state.selected - 1
    elseif state.selected > state.scroll + visible_count then
      state.scroll = state.selected - visible_count
    end
    state.scroll = math.max(0, math.min(math.max(0, n - visible_count), state.scroll))
  end

  local function build_layout(cr)
    local L = { hits = {}, x = panel_x }
    local inner_w = panel_w - 2 * padding
    local x = panel_x + padding
    local y = panel_top + padding

    -- Header: Bluetooth + switch.
    local title_layout, _, title_h = layout_text(cr, "Bluetooth", desc_label, inner_w)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }

    local sw_h = math.max(18, math.floor(base_font * 96 / 72 * 1.55 + 0.5))
    local sw_w = math.max(34, math.floor(sw_h * 1.85))
    local toggle = {
      x = panel_x + panel_w - padding - sw_w,
      y = y + math.floor((title_h - sw_h) / 2),
      w = sw_w, h = sw_h, kind = "toggle",
    }
    L.toggle = toggle
    L.hits[#L.hits + 1] = toggle
    y = y + title_h + tight

    local st = state.status
    local status_text, status_color
    if not st.available then
      status_text = "BlueZ (bluetoothctl) is not available"
      status_color = t.muted
    elseif not st.controller then
      status_text = "No Bluetooth controller found"
      status_color = t.muted
    elseif not st.powered then
      status_text = "Bluetooth is off"
      status_color = t.muted
    elseif st.connected_count > 0 then
      if st.connected_count == 1 then
        status_text = "Connected to " .. (st.connected_name ~= "" and st.connected_name or "device")
      else
        status_text = tostring(st.connected_count) .. " devices connected"
      end
      status_color = t.accent
    end
    if status_text then
      local status_layout, _, status_h = layout_text(cr, status_text, desc_sub, inner_w)
      L.status = { layout = status_layout, x = x, y = y, h = status_h, color = status_color }
      y = y + status_h
    end

    if state.error and state.error ~= "" and state.mode ~= "connecting" then
      y = y + gap
      local err_layout, _, err_h = layout_text(cr, state.error, desc_sub, inner_w)
      L.error = { layout = err_layout, x = x, y = y, h = err_h }
      y = y + err_h
    end

    y = y + gap
    L.divider_y = y
    y = y + gap

    if state.mode == "connecting" then
      local name = state.connecting_name or "device"
      local msg_layout, _, msg_h = layout_text(cr,
        (state.connecting_verb or "Connecting to") .. " " .. name .. "…",
        desc_title, inner_w)
      L.connecting = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h + tight
      local hint_layout, _, hint_h = layout_text(cr, "Waiting for BlueZ", desc_sub, inner_w)
      L.connecting_hint = { layout = hint_layout, x = x, y = y, h = hint_h }
      y = y + hint_h
      L.h = y + padding - panel_top
      L.panel_rect = { x = panel_x, y = panel_top, w = panel_w, h = L.h }
      state.panel = L.panel_rect
      return L
    end

    local adv_btn_h = math.max(30, math.floor(button_padding_v * 2 +
      base_font * 96 / 72 * 1.25))
    local _, sample_h, _, sub_sample_h, row_h =
      UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
    local row_gap = gap
    local row_step = row_h + row_gap

    -- List heading + refresh.
    local dev_label, _, dev_label_h = layout_text(cr, "Devices", desc_label, inner_w - gap * 3)
    L.dev_label = { layout = dev_label, x = x, y = y, h = dev_label_h }
    local refresh_layout, refresh_w, refresh_h = layout_text(cr, "\u{e5d5}", desc_icon_small)
    local refresh_hit = math.max(gap * 2, math.floor(math.max(refresh_w, refresh_h) + gap * 2))
    local refresh_rect = {
      x = panel_x + panel_w - padding - refresh_hit,
      y = y + math.floor((dev_label_h - refresh_hit) / 2),
      w = refresh_hit, h = refresh_hit,
      kind = "rescan",
    }
    L.refresh = { layout = refresh_layout, w = refresh_w, h = refresh_h, rect = refresh_rect }
    L.hits[#L.hits + 1] = refresh_rect
    y = y + dev_label_h + gap

    if not st.available then
      local msg_layout, _, msg_h = layout_text(cr,
        "Install BlueZ (bluetoothctl) to manage Bluetooth.", desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    elseif not st.controller then
      local msg_layout, _, msg_h = layout_text(cr,
        "No Bluetooth controller was found on this system.", desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    elseif not st.powered then
      local msg_layout, _, msg_h = layout_text(cr,
        "Bluetooth is turned off. Use the switch above to turn it on.", desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    elseif #state.devices == 0 then
      local msg_layout, _, msg_h = layout_text(cr,
        "No devices found. Press refresh to scan for nearby devices.",
        desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    else
      local remaining = max_panel_h - (y - panel_top) - padding - gap - adv_btn_h
      local max_visible = math.max(3, math.min(8, math.floor(remaining / row_step)))
      local visible_count = math.min(#state.devices, max_visible)
      clamp_scroll(visible_count)
      L.visible_count = visible_count
      L.row_step = row_step
      L.rows = {}
      for vi = 1, visible_count do
        local idx = state.scroll + vi
        local dev = state.devices[idx]
        if dev then
          local row = {
            x = x, y = y + (vi - 1) * row_step, w = inner_w, h = row_h,
            kind = "device", device = dev, index = idx,
          }
          local action_glyph = dev.connected and "\u{e16f}" or "\u{e157}"
          local action_layout, action_w, action_h = layout_text(cr, action_glyph,
            desc_icon_small)
          local action_hit = math.max(gap * 2,
            math.floor(math.max(action_w, action_h) + gap * 2))
          local action_rect = {
            x = row.x + row.w - button_padding - action_hit,
            y = row.y + math.floor((row.h - action_hit) / 2),
            w = action_hit, h = action_hit,
            kind = "device_toggle", device = dev, index = idx,
          }
          row.action = { layout = action_layout, w = action_w, h = action_h,
            rect = action_rect }
          L.rows[#L.rows + 1] = row
          L.hits[#L.hits + 1] = action_rect
          L.hits[#L.hits + 1] = row
        end
      end
      y = y + visible_count * row_step - row_gap
      L.list_bottom = y
      if #state.devices > visible_count then
        local sb_w = math.max(2, math.floor(spacing / 4 + 0.5))
        L.scrollbar = { x = panel_x + panel_w - padding - sb_w, w = sb_w,
          y = L.rows[1].y, h = visible_count * row_step - row_gap }
      end
    end

    local adv_layout, adv_w = layout_text(cr, "Advanced Bluetooth Settings", desc_text)
    local advanced = {
      x = x, y = y + gap, w = inner_w, h = adv_btn_h, kind = "advanced_bluetooth",
      layout = adv_layout, label_w = adv_w,
    }
    L.advanced = advanced
    L.hits[#L.hits + 1] = advanced
    y = advanced.y + adv_btn_h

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
    local st = state.status

    UIKit.draw_panel(cr, L.x, L.panel_rect.y, L.panel_rect.w, L.panel_rect.h, corner, t)

    draw_text(cr, L.title.layout, L.title.x, L.title.y, t.fg, 1)

    -- Toggle switch.
    local tg = L.toggle
    local tg_hover = point_in(tg, state.pointer.x, state.pointer.y)
    cr:new_path()
    rounded_rect(cr, tg.x, tg.y, tg.w, tg.h, tg.h / 2)
    set_color(cr, (st.powered and not tg_hover) and t.accent or
      (tg_hover and t.accent or t.surface_alt), 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, (tg_hover or st.powered) and t.accent or t.border, 1)
    cr:stroke()
    local knob_r = math.max(3, tg.h / 2 - math.max(2, math.floor(spacing / 5 + 0.5)))
    local knob_x = st.powered and (tg.x + tg.w - tg.h / 2) or (tg.x + tg.h / 2)
    cr:new_path()
    cr:arc(knob_x, tg.y + tg.h / 2, knob_r, 0, 2 * math.pi)
    set_color(cr, st.powered and t.accent_fg or t.muted, 1)
    cr:fill()

    if L.status then
      draw_text(cr, L.status.layout, L.status.x, L.status.y, L.status.color or t.muted, 1)
    end
    if L.error then
      draw_text(cr, L.error.layout, L.error.x, L.error.y, t.urgent, 1)
    end

    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)

    if state.mode == "connecting" then
      draw_text(cr, L.connecting.layout, L.connecting.x, L.connecting.y, t.fg, 1)
      draw_text(cr, L.connecting_hint.layout, L.connecting_hint.x,
        L.connecting_hint.y, t.muted, 1)
      return true
    end

    if L.advanced then
      local b = L.advanced
      local hover = point_in(b, state.pointer.x, state.pointer.y)
      cr:new_path()
      rounded_rect(cr, b.x, b.y, b.w, b.h, corner)
      set_color(cr, hover and t.surface or t.surface_alt, 1)
      cr:fill_preserve()
      cr:set_line_width(1)
      set_color(cr, hover and t.accent or t.border, 1)
      cr:stroke()
      local lw, lh = b.layout:get_pixel_size()
      draw_text(cr, b.layout,
        math.floor(b.x + (b.w - lw) / 2),
        math.floor(b.y + (b.h - lh) / 2),
        hover and t.accent or t.fg, 1)
    end

    draw_text(cr, L.dev_label.layout, L.dev_label.x, L.dev_label.y, t.fg, 1)
    local rh = L.refresh.rect
    local rh_hover = point_in(rh, state.pointer.x, state.pointer.y)
    Icons.draw_centered(cr, "\u{e5d5}",
      math.floor(rh.x + rh.w / 2), math.floor(rh.y + rh.h / 2),
      desc_icon_small, (rh_hover or st.discovering) and t.accent or t.muted, 1)

    if L.empty then
      draw_text(cr, L.empty.layout, L.empty.x, L.empty.y, t.muted, 1)
    end

    if L.rows then
      local _, sample_h, _, sub_sample_h =
        UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
      local icon_col = math.max(sample_h, button_padding)
      for _, row in ipairs(L.rows) do
        local dev = row.device
        local hover = point_in(row, state.pointer.x, state.pointer.y)
        local selected = row.index == state.selected
        if hover or selected then
          UIKit.draw_row_highlight(cr, row, t, corner)
        end
        local glyph = DEVICE_GLYPHS[dev.icon] or "\u{e1a7}"
        Icons.draw_centered(cr, glyph,
          math.floor(row.x + button_padding + icon_col / 2),
          math.floor(row.y + row.h / 2),
          desc_icon, dev.connected and t.accent or t.muted, 1)

        local action = row.action
        local action_hover = action and point_in(action.rect,
          state.pointer.x, state.pointer.y)
        local text_x = row.x + button_padding + icon_col + gap
        local right_boundary = action and (action.rect.x - gap)
          or (row.x + row.w - button_padding)
        local text_w = math.max(40, right_boundary - text_x)
        local title_layout, _, title_h = layout_text(cr, dev.name, desc_title, text_w)
        local sub_text = (dev.blocked and "Blocked")
          or dev.connected and "Connected"
          or (dev.paired and "Paired" or "Available")
        sub_text = sub_text .. " · " .. dev.address
        local sub_layout = layout_text(cr, sub_text, desc_sub, text_w)
        local title_y = row.y + math.floor((row.h - (title_h + tight + sub_sample_h)) / 2)
        draw_text(cr, title_layout, text_x, title_y, t.fg, 1)
        draw_text(cr, sub_layout, text_x, title_y + title_h + tight,
          dev.connected and t.accent or (dev.blocked and t.urgent or t.muted), 1)
        if action then
          Icons.draw_centered(cr, dev.connected and "\u{e16f}" or "\u{e157}",
            math.floor(action.rect.x + action.rect.w / 2),
            math.floor(action.rect.y + action.rect.h / 2),
            desc_icon_small,
            (action_hover or hover) and t.accent
              or (dev.connected and t.accent or t.muted), 1)
        end
      end
      if L.scrollbar then
        local n = #state.devices
        local vc = L.visible_count
        UIKit.draw_scrollbar(cr, L.scrollbar, t, state.scroll, math.max(1, n - vc), vc, n)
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

  local function handle_click(x, y)
    if not state.panel or not point_in(state.panel, x, y) then
      finish()
      return true
    end
    if state.job then return true end
    local hit = hit_at(x, y)
    if not hit then return true end
    if hit.kind == "toggle" then
      if not state.status.available or not state.status.controller then return true end
      local want = not state.status.powered
      require("signal.quick").clear_airplane()
      local ok, err = B.set_power(want)
      state.mode = "list"
      state.error = ok and "" or tostring(err)
      refresh_status()
      if ok and want then pcall(B.start_scan, 6) end
      refresh_devices()
      area:queue_draw()
      if ok and want then
        GLib.timeout_add(GLib.PRIORITY_DEFAULT, 800, function()
          if closing or state.mode ~= "list" then return false end
          refresh_devices()
          area:queue_draw()
          return false
        end)
      end
    elseif hit.kind == "rescan" then
      if state.status.powered then
        pcall(B.start_scan, 6)
      end
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, function()
        if closing then return false end
        refresh_devices()
        area:queue_draw()
        return false
      end)
    elseif hit.kind == "advanced_bluetooth" then
      open_advanced_bluetooth()
      finish()
    elseif hit.kind == "device" or hit.kind == "device_toggle" then
      state.selected = hit.index
      state.error = ""
      activate_device(hit.device)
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

  area.on_scroll_event = function(_, event)
    if state.mode ~= "list" or #state.devices == 0 then return true end
    local dy = 0
    local ds = tostring(event.direction)
    if event.direction == 0 or ds == "UP" then dy = -1
    elseif event.direction == 1 or ds == "DOWN" then dy = 1
    elseif event.direction == 4 or ds == "SMOOTH" then
      local v = tonumber(event.delta_y) or 0
      if v < 0 then dy = -1 elseif v > 0 then dy = 1 end
    end
    if dy ~= 0 then
      state.selected = math.max(0, math.min(#state.devices, state.selected + dy))
      clamp_scroll(math.min(8, #state.devices))
      area:queue_draw()
    end
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if state.mode == "connecting" then
      if k == Gdk.KEY_Escape or k == Gdk.KEY_q then finish(); return true end
      return false
    elseif k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      finish()
      return true
    elseif k == Gdk.KEY_Down or k == Gdk.KEY_j then
      state.selected = math.min(#state.devices, state.selected + 1)
      area:queue_draw()
      return true

    elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
      state.selected = math.max(0, state.selected - 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Page_Down then
      if #state.devices > 0 then
        if state.selected == 0 then
          state.selected = 1
        else
          state.selected = math.min(#state.devices, state.selected + 5)
        end
      end
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Page_Up then
      state.selected = math.max(0, state.selected - 5)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Home then
      state.selected = #state.devices > 0 and 1 or 0
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_End then
      state.selected = #state.devices > 0 and #state.devices or 0
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      local dev = state.devices[state.selected]
      if dev then activate_device(dev) end
      return true
    elseif k == Gdk.KEY_r then
      if state.status.powered then pcall(B.start_scan, 6) end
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

  -- Poll the active bluetoothctl connect job.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 140, function()
    if closing then return false end
    local job = state.job
    if job and U.exists(job.status) then
      local code = tonumber((U.read(job.status) or "1"):match("%d+")) or 1
      local log_text = U.read(job.log) or ""
      state.job = nil
      os.remove(job.status)
      state.mode = "list"
      state.connecting_name = nil
      local lower = log_text:lower()
      local failed = code ~= 0 or lower:match("failed") ~= nil or
        lower:match("not available") ~= nil
      if not failed then
        state.error = ""
      else
        local verb = job.kind == "pair" and "pair with " or "connect to "
        state.error = "Could not " .. verb .. tostring(job.device.name) .. ": " ..
          U.log_error_line(log_text, code, "Bluetooth request failed", {
            skip = { "^Attempting ", "^Changing ", "^Device ", "^%[" },
          })
      end
      refresh_devices(job.device.address)
      area:queue_draw()
    end
    return true
  end)

  -- Refresh status/device list periodically while browsing/discovering.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1500, function()
    if closing then return false end
    if state.mode == "list" and not state.job then
      local keep = state.devices[state.selected] and state.devices[state.selected].address
      refresh_devices(keep)
      area:queue_draw()
    end
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
end

return M
