-- Floating Wi-Fi dropdown opened from the Waybar network icon.
-- Uses NetworkManager via nmcli; all visuals are Cairo/Pango from ~/.config/signal-de/theme.conf
-- matching the media dropdown, launcher and logout overlay.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local N = require("signal.network")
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
local trim = UIKit.trim

function M.run(opts)
  opts = opts or {}
  UIKit.init_app("signal-de-wifi", "Wi-Fi")

  N.cleanup_secret()
  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Wi-Fi",
    namespace = "signal-de-wifi",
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

  local panel_w = UIKit.dropdown_width(m, SW)
  local panel_x, panel_top, max_panel_h = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    status = { available = true, enabled = false, ssid = "", state = "" },
    loading = opts.prefetch == nil,
    networks = {},
    wired = nil,
    scanning = false,
    selected = 0, -- 0 = no cursor selection; connected network gets the selected highlight
    scroll = 0,
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    mode = "list", -- list | password | connecting
    target = nil,
    password = "",
    error = "",
    job = nil,
    caret_on = true,
  }

  local function refresh_networks(preferred_ssid, prefetched)
    local old_ssid = state.networks[state.selected] and
      state.networks[state.selected].ssid
    local list, st, wired
    if prefetched then
      list, st, wired = N.snapshot_finish(prefetched)
    else
      list, st, wired = N.snapshot_with_wired()
    end
    state.status = st
    state.networks = list
    state.wired = wired
    state.loading = false
    if #list > 0 then state.scanning = false end
    local target_ssid = preferred_ssid or old_ssid
    if #list == 0 then
      state.selected = 0
      state.scroll = 0
    elseif target_ssid then
      local found = false
      for i, n in ipairs(list) do
        if n.ssid == target_ssid then state.selected = i; found = true; break end
      end
      if not found then state.selected = 0 end
    elseif state.selected > #list then
      state.selected = 0
    end
    if state.selected == 0 then state.scroll = 0 end
    state.scroll = math.max(0, state.scroll)
  end

  local function refresh_status()
    state.status = N.status()
  end

  -- Prefetched by the CLI before lua-lgi/GTK import, so the first frame can
  -- already contain the network list and wired summary.
  if opts.prefetch then
    refresh_networks(nil, opts.prefetch)
    opts.prefetch = nil
  end

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    if not state.job then N.cleanup_secret() end
    Gtk.main_quit()
  end
  UI.on_close(finish)

  -- Enter the "scanning" empty state and fall back to the "no networks"
  -- message after a grace period, so a genuine empty scan doesn't spin forever.
  local function begin_scan()
    state.scanning = true
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 4000, function()
      if closing then return false end
      state.scanning = false
      area:queue_draw()
      return false
    end)
  end

  local function open_advanced_network()
    local cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " " .. U.shell_quote("network")
    U.spawn_detached(cmd)
  end

  local function start_connect(net, password, saved_name, use_ask)
    if state.connecting or state.job then return end
    local secret = nil
    if password and password ~= "" then
      secret = N.write_secret(password, saved_name and "passwd-file" or "ask")
    end
    local cmd = N.connect_command(net.ssid, saved_name, secret, use_ask)
    U.mkdir(S.LOGS)
    local log = S.LOGS .. "/wifi-connect.log"
    local status = S.LOGS .. "/wifi-connect.status"
    os.remove(status)
    U.spawn(cmd, log, status)
    state.job = {
      status = status, log = log, network = net,
      secret = secret,
      had_password = password ~= nil and password ~= "" or false,
    }
    state.error = ""
    state.mode = "connecting"
    if net.ssid then state.connecting_ssid = net.ssid end
    area:queue_draw()
  end

  local function activate_network(net)
    if not net or state.job then return end
    if net.active then return end
    state.error = ""
    if net.secured and not net.saved then
      state.target = net
      state.mode = "password"
      state.password = ""
      area:queue_draw()
      return
    end
    if net.saved and net.saved_name then
      start_connect(net, nil, net.saved_name, false)
    else
      start_connect(net, nil, nil, false)
    end
  end

  local function submit_password()
    if not state.target then return end
    if state.password == "" then
      state.error = "Enter the network password"
      area:queue_draw()
      return
    end
    local net = state.target
    local saved_name = net.saved and net.saved_name or nil
    start_connect(net, state.password, saved_name, true)
  end

  local function cancel_password()
    state.mode = "list"
    state.target = nil
    state.password = ""
    state.error = ""
    area:queue_draw()
  end

  local function clamp_scroll(visible_count)
    local n = #state.networks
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

    -- Header: Wi-Fi + switch.
    local title_layout, _, title_h = layout_text(cr, "Wi-Fi", desc_label, inner_w)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }

    local sw_h, sw_w = UIKit.toggle_size(base_font, spacing)
    local toggle = {
      x = panel_x + panel_w - padding - sw_w,
      y = y + math.floor((title_h - sw_h) / 2),
      w = sw_w, h = sw_h, kind = "toggle",
    }
    L.toggle = toggle
    L.hits[#L.hits + 1] = toggle
    y = y + title_h + tight

    local st = state.status
    if state.error and state.error ~= "" and state.mode ~= "password" then
      y = y + gap
      local err_layout, _, err_h = layout_text(cr, state.error, desc_sub, inner_w)
      L.error = { layout = err_layout, x = x, y = y, h = err_h }
      y = y + err_h
    end

    y = y + gap
    L.divider_y = y
    y = y + gap

    if state.mode == "password" then
      local net = state.target or { ssid = "Wi-Fi", security = "" }
      local head_layout, _, head_h = layout_text(cr, "Connect to " .. tostring(net.ssid),
        desc_title, inner_w)
      L.prompt_title = { layout = head_layout, x = x, y = y, h = head_h }
      y = y + head_h + tight
      local info_text = net.secured and (net.security ~= "" and net.security or "Secured network")
        or "Open network"
      local info_layout, _, info_h = layout_text(cr, info_text, desc_sub, inner_w)
      L.prompt_info = { layout = info_layout, x = x, y = y, h = info_h }
      y = y + info_h + gap
      if state.error and state.error ~= "" then
        local err_layout, _, err_h = layout_text(cr, state.error, desc_sub, inner_w)
        L.prompt_error = { layout = err_layout, x = x, y = y, h = err_h }
        y = y + err_h + gap
      end
      local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_text)
      local field_h = math.max(32, math.floor(button_padding_v * 2 + sample_h))
      L.field = { x = x, y = y, w = inner_w, h = field_h, kind = "field" }
      L.hits[#L.hits + 1] = L.field
      y = y + field_h + gap

      local btn_h = math.max(30, math.floor(button_padding_v * 2 + base_font * 96 / 72 * 1.25))
      local btn_min_w = math.max(92, math.floor(button_padding * 4))
      local cancel_layout, cancel_w = layout_text(cr, "Cancel", desc_text)
      local connect_layout, connect_w = layout_text(cr, "Connect", desc_text)
      local cancel_btn_w = math.max(btn_min_w, cancel_w + 2 * button_padding)
      local connect_btn_w = math.max(btn_min_w, connect_w + 2 * button_padding)
      local btn_gap = gap
      local total_w = cancel_btn_w + btn_gap + connect_btn_w
      if total_w > inner_w then
        local shrink = (total_w - inner_w) / 2
        cancel_btn_w = cancel_btn_w - shrink
        connect_btn_w = connect_btn_w - shrink
        total_w = inner_w
      end
      local bx = panel_x + math.floor((panel_w - total_w) / 2)
      local cancel_rect = {
        x = bx, y = y, w = math.floor(cancel_btn_w + 0.5), h = btn_h,
        kind = "cancel", layout = cancel_layout,
      }
      local connect_rect = {
        x = bx + math.floor(cancel_btn_w + 0.5) + btn_gap, y = y,
        w = math.floor(connect_btn_w + 0.5), h = btn_h,
        kind = "connect", layout = connect_layout,
      }
      L.cancel_btn = cancel_rect
      L.connect_btn = connect_rect
      L.hits[#L.hits + 1] = cancel_rect
      L.hits[#L.hits + 1] = connect_rect
      y = y + btn_h
      L.h = y + padding - panel_top
      L.panel_rect = { x = panel_x, y = panel_top, w = panel_w, h = L.h }
      state.panel = L.panel_rect
      return L
    end

    if state.mode == "connecting" then
      local ssid = state.connecting_ssid or ""
      local msg_layout, _, msg_h = layout_text(cr, "Connecting to " .. ssid .. "…", desc_title, inner_w)
      L.connecting = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h + tight
      local hint_layout, _, hint_h = layout_text(cr, "Waiting for NetworkManager", desc_sub, inner_w)
      L.connecting_hint = { layout = hint_layout, x = x, y = y, h = hint_h }
      y = y + hint_h
      L.h = y + padding - panel_top
      L.panel_rect = { x = panel_x, y = panel_top, w = panel_w, h = L.h }
      state.panel = L.panel_rect
      return L
    end

    -- List mode (Advanced Network Settings is placed below the list).
    local adv_btn_h = math.max(30, math.floor(button_padding_v * 2 +
      base_font * 96 / 72 * 1.25))

    -- Pre-measure the wired summary so the Wi-Fi list above it can be sized to
    -- keep the whole panel on screen (the list used to ignore it and overflow).
    local wired_section = nil
    if state.wired then
      local w = state.wired
      local wl_layout, _, wl_h = layout_text(cr, "Wired", desc_label, inner_w - 30)
      local title = (w.name and w.name ~= "" and w.name) or "Wired"
      local title_layout, _, title_h = layout_text(cr, title, desc_title,
        inner_w - 2 * button_padding)
      -- Label/value rows: a muted label on the left, the value aligned after it.
      local rows = {}
      if w.ipv4_addresses ~= "" then rows[#rows + 1] = { "IP address", w.ipv4_addresses } end
      if w.ipv4_gateway ~= "" then rows[#rows + 1] = { "Gateway", w.ipv4_gateway } end
      if w.ipv4_dns ~= "" then rows[#rows + 1] = { "DNS", w.ipv4_dns } end
      local label_col = 0
      for _, r in ipairs(rows) do
        local _, lw = layout_text(cr, r[1], desc_sub)
        if lw > label_col then label_col = lw end
      end
      label_col = label_col + gap
      local value_w = inner_w - 2 * button_padding - label_col
      local row_layouts, details_h = {}, 0
      for i, r in ipairs(rows) do
        local ll = layout_text(cr, r[1], desc_sub)
        local vl, _, vh = layout_text(cr, r[2], desc_text, value_w)
        row_layouts[i] = { label = ll, value = vl, h = vh }
        details_h = details_h + vh + tight
      end
      if #rows > 0 then details_h = details_h - tight end
      local card_h = button_padding_v * 2 + title_h +
        (#rows > 0 and tight + details_h or 0)
      wired_section = {
        label_layout = wl_layout, label_h = wl_h,
        title_layout = title_layout, title_h = title_h,
        label_col = label_col,
        rows = row_layouts,
        card_h = card_h,
        total_h = gap + wl_h + gap + card_h + gap,
      }
    end

    if state.loading then
      local msg_layout, _, msg_h = layout_text(cr, "Loading networks…",
        desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    elseif not st.available then
      local msg_layout, _, msg_h = layout_text(cr, "Install NetworkManager to manage Wi-Fi.",
        desc_text, inner_w)
      L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
      y = y + msg_h
    else
      -- Networks (Wi-Fi access points) appear only when Wi-Fi is on; the header
      -- toggle already shows an off radio, so hide the list entirely then.
      if st.enabled then
        local net_label, _, net_label_h = layout_text(cr, "Networks", desc_label, inner_w - 30)
        L.net_label = { layout = net_label, x = x, y = y, h = net_label_h }
        local refresh_layout, refresh_w, refresh_h = layout_text(cr, "\u{e5d5}", desc_icon_small)
        local refresh_hit = math.max(gap * 2, math.floor(math.max(refresh_w, refresh_h) + gap * 2))
        local refresh_rect = {
          x = panel_x + panel_w - padding - refresh_hit,
          y = y + math.floor((net_label_h - refresh_hit) / 2),
          w = refresh_hit, h = refresh_hit,
          kind = "rescan",
        }
        L.refresh = { layout = refresh_layout, w = refresh_w, h = refresh_h, rect = refresh_rect }
        L.hits[#L.hits + 1] = refresh_rect
        y = y + net_label_h + gap

        if #state.networks == 0 then
          local msg = state.scanning and "Scanning…" or "No networks found. Press refresh to scan."
          local msg_layout, _, msg_h = layout_text(cr, msg, desc_text, inner_w)
          L.empty = { layout = msg_layout, x = x, y = y, h = msg_h }
          y = y + msg_h
        else
          local _, sample_h, _, sub_sample_h, row_h =
            UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
          local row_gap = gap
          local row_step = row_h + row_gap
          local remaining = max_panel_h - (y - panel_top) - padding - gap - adv_btn_h -
            (wired_section and wired_section.total_h or 0)
          local max_visible = math.max(3, math.min(5, math.floor(remaining / row_step)))
          local visible_count = math.min(#state.networks, max_visible)
          clamp_scroll(visible_count)
          L.visible_count = visible_count
          L.row_step = row_step
          L.rows = {}
          for vi = 1, visible_count do
            local idx = state.scroll + vi
            local net = state.networks[idx]
            if net then
              local row = {
                x = x, y = y + (vi - 1) * row_step, w = inner_w, h = row_h,
                kind = "network", network = net, index = idx,
              }
              L.rows[#L.rows + 1] = row
              L.hits[#L.hits + 1] = row
            end
          end
          y = y + visible_count * row_step - row_gap
          L.list_bottom = y
          if #state.networks > visible_count then
            local sb_w = math.max(2, math.floor(spacing / 4 + 0.5))
            L.scrollbar = { x = panel_x + panel_w - padding - sb_w, w = sb_w,
              y = L.rows[1].y, h = visible_count * row_step - row_gap }
          end
        end
      end

      -- Wired summary (below Networks) when an ethernet connection is active.
      if wired_section then
        y = y + gap
        L.wired_label = { layout = wired_section.label_layout, x = x, y = y,
          h = wired_section.label_h }
        y = y + wired_section.label_h + gap
        L.wired_card = {
          x = x, y = y, w = inner_w, h = wired_section.card_h,
          title = wired_section.title_layout, title_h = wired_section.title_h,
          label_col = wired_section.label_col,
          rows = wired_section.rows,
        }
        y = y + wired_section.card_h + gap
      end
    end

    local adv_layout, adv_w = layout_text(cr, "Advanced Network Settings", desc_text)
    local advanced = {
      x = x, y = y + gap, w = inner_w, h = adv_btn_h, kind = "advanced_network",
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
    UIKit.draw_toggle(cr, tg, st.enabled, t, { hover = tg_hover, spacing = spacing })

    if L.error then
      draw_text(cr, L.error.layout, L.error.x, L.error.y, t.urgent, 1)
    end

    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)

    if state.mode == "password" then
      draw_text(cr, L.prompt_title.layout, L.prompt_title.x, L.prompt_title.y, t.fg, 1)
      draw_text(cr, L.prompt_info.layout, L.prompt_info.x, L.prompt_info.y, t.muted, 1)
      if L.prompt_error then
        draw_text(cr, L.prompt_error.layout, L.prompt_error.x, L.prompt_error.y, t.urgent, 1)
      end
      local f = L.field
      cr:new_path()
      rounded_rect(cr, f.x, f.y, f.w, f.h, corner)
      set_color(cr, t.surface_alt, 1)
      cr:fill_preserve()
      cr:set_line_width(1)
      set_color(cr, t.accent, 1)
      cr:stroke()
      local inner_x = f.x + button_padding
      local inner_y = f.y + math.floor((f.h - L.prompt_title.h) / 2)
      local sample_l, _, sample_h = layout_text(cr, "Ag", desc_text)
      local text_y = f.y + math.floor((f.h - sample_h) / 2)
      if state.password == "" then
        local ph = layout_text(cr, "Password", desc_text, f.w - 2 * button_padding)
        draw_text(cr, ph, inner_x, text_y, t.muted, 1)
      else
        local masked = string.rep("●", utf8.len(state.password) or #state.password)
        local pw_layout, pw_w, _ = layout_text(cr, masked, desc_text, f.w - 2 * button_padding - 2)
        draw_text(cr, pw_layout, inner_x, text_y, t.fg, 1)
        if state.caret_on then
          local cx = math.min(inner_x + pw_w + 2, f.x + f.w - button_padding - 1)
          local caret_h = math.floor(sample_h * 0.95)
          set_color(cr, t.accent, 1)
          cr:set_line_width(1)
          cr:move_to(cx, f.y + math.floor((f.h - caret_h) / 2))
          cr:line_to(cx, f.y + math.floor((f.h - caret_h) / 2) + caret_h)
          cr:stroke()
        end
      end

      for _, b in ipairs({ L.cancel_btn, L.connect_btn }) do
        local hover = point_in(b, state.pointer.x, state.pointer.y)
        local primary = b.kind == "connect"
        cr:new_path()
        rounded_rect(cr, b.x, b.y, b.w, b.h, corner)
        if primary then
          set_color(cr, hover and t.accent or t.surface_alt, 1)
          cr:fill_preserve()
          cr:set_line_width(1)
          set_color(cr, (hover or primary) and t.accent or t.border, 1)
          cr:stroke()
        else
          set_color(cr, hover and t.surface or t.surface_alt, 1)
          cr:fill_preserve()
          cr:set_line_width(1)
          set_color(cr, hover and t.accent or t.border, 1)
          cr:stroke()
        end
        local lw, lh = b.layout:get_pixel_size()
        draw_text(cr, b.layout, math.floor(b.x + (b.w - lw) / 2),
          math.floor(b.y + (b.h - lh) / 2),
          primary and hover and t.accent_fg or t.fg, 1)
      end
      return true
    end

    if state.mode == "connecting" then
      draw_text(cr, L.connecting.layout, L.connecting.x, L.connecting.y, t.fg, 1)
      draw_text(cr, L.connecting_hint.layout, L.connecting_hint.x, L.connecting_hint.y, t.muted, 1)
      return true
    end

    if L.advanced then
      local b = L.advanced
      UIKit.draw_button(cr, b, b.layout, t, corner, point_in(b, state.pointer.x, state.pointer.y))
    end

    if L.net_label then
      draw_text(cr, L.net_label.layout, L.net_label.x, L.net_label.y, t.fg, 1)
    end
    if L.refresh then
      local rh = L.refresh.rect
      local rh_hover = point_in(rh, state.pointer.x, state.pointer.y)
      Icons.draw_centered(cr, "\u{e5d5}",
        math.floor(rh.x + rh.w / 2), math.floor(rh.y + rh.h / 2),
        desc_icon_small, rh_hover and t.accent or t.muted, 1)
    end

    if L.empty then
      draw_text(cr, L.empty.layout, L.empty.x, L.empty.y, t.muted, 1)
    end

    if L.rows then
      local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_text)
      local sub_sample, _, sub_sample_h = layout_text(cr, "Ag", desc_sub)
      local icon_col = math.max(sample_h, button_padding)
      for _, row in ipairs(L.rows) do
        local net = row.network
        local hover = point_in(row, state.pointer.x, state.pointer.y)
        local selected = row.index == state.selected

        -- Right-side indicators: connected check, security lock, signal %.
        local right_x = row.x + row.w - button_padding
        local pct_text = tostring(net.signal or 0) .. "%"
        local pct_layout, pct_w, pct_h = layout_text(cr, pct_text, desc_sub)
        local pct_x = right_x - pct_w
        local lock_layout, lock_w, lock_h, lock_x = nil, 0, 0, nil
        if net.secured then
          lock_layout, lock_w, lock_h = layout_text(cr, "\u{e897}", desc_icon_small)
          lock_x = pct_x - gap - lock_w
        end
        local check_layout, check_w, check_h, check_x = nil, 0, 0, nil
        if net.active then
          check_layout, check_w, check_h = layout_text(cr, "\u{e5ca}", desc_icon_small)
          check_x = (lock_x or pct_x) - gap - check_w
        end
        local right_boundary = check_x or lock_x or pct_x
        local text_x = row.x + button_padding + icon_col + gap
        local text_w = math.max(40, right_boundary - gap - text_x)
        local sub_text
        if net.active then
          sub_text = "Connected"
        elseif net.saved then
          sub_text = "Saved network"
        elseif net.secured then
          sub_text = net.security ~= "" and net.security or "Secured"
        else
          sub_text = "Open network"
        end
        -- Highlight the connected network like the selected audio device,
        -- plus keyboard/hover selection.
        UIKit.draw_option_entry(cr, {
          row = row, tight = tight, corner = corner,
          highlight = hover or selected or net.active,
          pad_x = button_padding, leading_width = icon_col, gap = gap,
          text_w = text_w,
          title = net.ssid, subtitle = sub_text,
          title_desc = desc_title, sub_desc = desc_sub,
          sub_sample_h = sub_sample_h,
          title_color = t.fg,
          subtitle_color = net.active and t.accent or t.muted,
          leading = function(_, r, lw, alpha)
            Icons.draw_centered(cr, "\u{e63e}",
              math.floor(r.x + button_padding + lw / 2),
              math.floor(r.y + r.h / 2),
              desc_icon, net.active and t.accent or t.muted, alpha)
          end,
          trailing = function(_, info, alpha)
            draw_text(cr, pct_layout, pct_x,
              math.floor(row.y + (row.h - pct_h) / 2),
              net.active and t.accent or t.muted, alpha)
            if lock_layout then
              Icons.draw_centered(cr, "\u{e897}",
                math.floor(lock_x + lock_w / 2), math.floor(row.y + row.h / 2),
                desc_icon_small, net.active and t.accent or t.muted, alpha)
            end
            if check_layout then
              Icons.draw_centered(cr, "\u{e5ca}",
                math.floor(check_x + check_w / 2), math.floor(row.y + row.h / 2),
                desc_icon_small, t.accent, alpha)
            end
          end,
        }, t)
      end
      if L.scrollbar then
        local n = #state.networks
        local vc = L.visible_count
        UIKit.draw_scrollbar(cr, L.scrollbar, t, state.scroll, math.max(1, n - vc), vc, n)
      end
    end

    if L.wired_label then
      draw_text(cr, L.wired_label.layout, L.wired_label.x, L.wired_label.y, t.fg, 1)
    end
    if L.wired_card then
      local wc = L.wired_card
      cr:new_path()
      rounded_rect(cr, wc.x, wc.y, wc.w, wc.h, corner)
      set_color(cr, t.surface_alt, 1)
      cr:fill_preserve()
      cr:set_line_width(1)
      set_color(cr, t.border, 1)
      cr:stroke()
      local ty = wc.y + button_padding_v
      draw_text(cr, wc.title, wc.x + button_padding, ty, t.fg, 1)
      ty = ty + wc.title_h + tight
      for _, row in ipairs(wc.rows) do
        draw_text(cr, row.label, wc.x + button_padding, ty, t.muted, 1)
        draw_text(cr, row.value, wc.x + button_padding + wc.label_col, ty, t.fg, 1)
        ty = ty + row.h + tight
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
    if state.job or state.loading then return true end
    local hit = hit_at(x, y)
    if not hit then return true end
    if hit.kind == "toggle" then
      if not state.status.available then return true end
      local want = not state.status.enabled
      require("signal.quick").clear_airplane()
      N.set_wifi(want)
      state.mode = "list"
      state.target = nil
      state.password = ""
      state.error = ""
      refresh_status()
      if want then
        begin_scan()
        N.rescan_async()
      end
      refresh_networks()
      area:queue_draw()
      if want then
        GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, function()
          if closing or state.mode ~= "list" then return false end
          refresh_networks()
          area:queue_draw()
          return false
        end)
      end
    elseif hit.kind == "rescan" then
      begin_scan()
      N.rescan_async()
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
        if closing then return false end
        refresh_networks()
        area:queue_draw()
        return false
      end)
    elseif hit.kind == "advanced_network" then
      open_advanced_network()
      finish()
    elseif hit.kind == "network" then
      if hit.network.active then
        state.selected = 0
        area:queue_draw()
      else
        state.selected = hit.index
        activate_network(hit.network)
      end
    elseif hit.kind == "cancel" then
      cancel_password()
    elseif hit.kind == "connect" then
      submit_password()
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
    if state.loading or state.mode ~= "list" or #state.networks == 0 then return true end
    local dy = 0
    local ds = tostring(event.direction)
    if event.direction == 0 or ds == "UP" then dy = -1
    elseif event.direction == 1 or ds == "DOWN" then dy = 1
    elseif event.direction == 4 or ds == "SMOOTH" then
      local v = tonumber(event.delta_y) or 0
      if v < 0 then dy = -1 elseif v > 0 then dy = 1 end
    end
    if dy ~= 0 then
      state.selected = math.max(0, math.min(#state.networks, state.selected + dy))
      clamp_scroll(math.min(5, #state.networks))
      area:queue_draw()
    end
    return true
  end

  local function remove_last_utf8(s)
    if s == "" then return "" end
    local len = utf8.len(s)
    if not len then return "" end
    if len <= 1 then return "" end
    local off = utf8.offset(s, len)
    if not off then return "" end
    return s:sub(1, off - 1)
  end

  local function handle_key(event)
    local k = event.keyval
    if state.mode == "password" then
      if k == Gdk.KEY_Escape then
        cancel_password()
        return true
      elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
        submit_password()
        return true
      elseif k == Gdk.KEY_BackSpace then
        state.password = remove_last_utf8(state.password)
        state.error = ""
        area:queue_draw()
        return true
      end
      local state_bits = event.state or 0
      local ok_ctrl, is_ctrl = pcall(function()
        return (state_bits & Gdk.ModifierType.CONTROL_MASK) ~= 0
      end)
      if (ok_ctrl and is_ctrl) then return true end
      local ok_cp, cp = pcall(function() return Gdk.keyval_to_unicode(k) end)
      if ok_cp and cp and cp > 0 then
        local ok_ch, ch = pcall(utf8.char, cp)
        if ok_ch and ch and not ch:match("%c") then
          state.password = state.password .. ch
          state.error = ""
          area:queue_draw()
          return true
        end
      end
      return true
    elseif state.mode == "list" then
      if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
        finish()
        return true
      elseif k == Gdk.KEY_Down or k == Gdk.KEY_j then
        state.selected = math.min(#state.networks, state.selected + 1)
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
        state.selected = math.max(0, state.selected - 1)
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_Page_Down then
        if #state.networks > 0 then
          if state.selected == 0 then
            state.selected = 1
          else
            state.selected = math.min(#state.networks, state.selected + 5)
          end
        end
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_Page_Up then
        state.selected = math.max(0, state.selected - 5)
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_Home then
        state.selected = #state.networks > 0 and 1 or 0
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_End then
        state.selected = #state.networks > 0 and #state.networks or 0
        area:queue_draw()
        return true
      elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
        local net = state.networks[state.selected]
        if net then activate_network(net) end
        return true
      end
    elseif state.mode == "connecting" then
      if k == Gdk.KEY_Escape then
        finish()
        return true
      end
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

  -- Fall back to loading NetworkManager state after paint if no prefetch was
  -- supplied; otherwise just trigger the background rescan.
  UIKit.after_present(function()
    if closing then return end
    if state.loading then refresh_networks() end
    if state.status.available and state.status.enabled then
      begin_scan()
      N.rescan_async()
    end
    area:queue_draw()
  end)

  -- Poll the active nmcli connection job.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 140, function()
    if closing then return false end
    local job = state.job
    if job and U.exists(job.status) then
      local code = tonumber((U.read(job.status) or "1"):match("%d+")) or 1
      local log_text = U.read(job.log) or ""
      state.job = nil
      if job.secret then os.remove(job.secret) end
      os.remove(job.status)
      local was_password = job.had_password
      if code == 0 then
        state.mode = "list"
        state.target = nil
        state.password = ""
        state.error = ""
        state.connecting_ssid = nil
        state.selected = 0
        refresh_networks()
      else
        local err = U.log_error_line(log_text, code, "Connection failed", {
          skip = { "^Warning:" },
        })
        if not was_password and job.network.saved and job.network.secured then
          state.mode = "password"
          state.target = job.network
          state.password = ""
          state.error = "Saved connection could not activate — enter password"
        elseif was_password then
          state.mode = "password"
          state.error = err
        else
          state.mode = "list"
          state.error = "Could not connect to " .. tostring(job.network.ssid) .. ": " .. err
        end
        refresh_networks()
      end
      area:queue_draw()
    end
    return true
  end)

  -- Refresh the AP list periodically while browsing.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 2200, function()
    if closing then return false end
    if state.mode == "list" and not state.job and not state.loading then
      local keep = state.networks[state.selected] and state.networks[state.selected].ssid
      refresh_networks(keep)
      area:queue_draw()
    end
    return true
  end)

  -- Password caret blink.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 530, function()
    if closing then return false end
    state.caret_on = not state.caret_on
    if state.mode == "password" then area:queue_draw() end
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
end

return M
