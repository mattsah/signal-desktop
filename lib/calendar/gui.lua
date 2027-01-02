-- Floating calendar dropdown opened from the Waybar clock.
-- Shows a month grid plus upcoming cloud/local calendar events and mail
-- account summaries, styled like Signal's other dropdowns.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local Pango = lgi.require("Pango", "1.0")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local DT = require("signal.datetime")
local C = require("signal.calendar")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

local function layout_text(cr, text, desc, max_w)
  return UIKit.layout_text(cr, text, desc, max_w)
end

local function day_start(epoch)
  local d = os.date("*t", epoch)
  return os.time({ year = d.year, month = d.month, day = d.day, hour = 0, min = 0, sec = 0 })
end

local function event_end(ev) return ev["end"] or ev.start end

local function event_day_label(ev, today_epoch, short_pattern)
  if ev.all_day then return "All day" end
  local ev_day = day_start(ev.start)
  local diff = math.floor((ev_day - today_epoch) / 86400 + 0.5)
  if diff == 0 then return "Today" end
  if diff == 1 then return "Tomorrow" end
  if diff == -1 then return "Yesterday" end
  return os.date(short_pattern, ev.start)
end

local function event_time_label(ev, time_pattern)
  if ev.all_day then return "All day" end
  return os.date(time_pattern, ev.start)
end

local function event_heading(ev, today_epoch, short_pattern)
  return event_day_label(ev, today_epoch, short_pattern)
end

local function event_subtitle(ev)
  local parts = {}
  if ev.location and ev.location ~= "" then
    parts[#parts + 1] = ev.location:gsub("\n", " ")
  end
  if ev.account_name and ev.account_name ~= "" then
    local name = ev.account_name
    if ev.account_email and ev.account_email ~= "" and name ~= ev.account_email then
      name = name .. " · " .. ev.account_email
    end
    parts[#parts + 1] = name
  end
  return table.concat(parts, " · ")
end

local function mtime(path)
  local ok, _, out = U.run("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return 0 end
  return tonumber((out or ""):match("%d+")) or 0
end

function M.run(opts)
  opts = opts or {}
  UIKit.init_app("signal-de-calendar", "Calendar")

  local t = T.load()
  local raw_theme = T.load_raw()
  local dt_conf = DT.config(raw_theme)
  local time_pattern = DT.time_pattern(raw_theme)
  local short_date_pattern = DT.date_short(raw_theme)
  local long_date_pattern = DT.date_long(raw_theme)
  local weekday_names = DT.weekday_labels(raw_theme)
  local surface = UIKit.create_surface({
    title = "Calendar",
    namespace = "signal-de-calendar",
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local spacing = m.spacing
  local padding, button_padding = m.padding, m.button_padding
  local button_padding_v, corner = m.button_padding_v, m.corner
  local base_font, gap, tight, bar_h = m.base_font, m.gap, m.tight, m.bar_h

  local desc_title = UIKit.make_desc(t.font, base_font, true)
  local desc_label = UIKit.make_desc(t.font, base_font, true)
  local desc_text = UIKit.make_desc(t.font, base_font, false)
  local desc_sub = UIKit.make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.5 + 0.5))
  local desc_icon_small = Icons.desc(math.floor(base_font * 96 / 72 * 1.2 + 0.5))

  -- The calendar dropdown stays centered under the centered Waybar clock and
  -- uses the same shared width formula as every other dropdown panel.
  local panel_w = UIKit.dropdown_width(m, SW)
  local panel_x = math.floor((SW - panel_w) / 2)
  local panel_top = bar_h + gap
  local max_panel_h = math.max(220, SH - panel_top - (padding + gap))

  local snapshot = opts.snapshot
  local state = {
    loading = snapshot == nil,
    events = snapshot and snapshot.events or {},
    mail = snapshot and snapshot.mail or {},
    has_calendars = snapshot and snapshot.has_calendars or nil,
    today = snapshot and day_start(snapshot.now or os.time()) or nil,
    scroll = 0,
    selected = 0,
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    syncing = opts.syncing == true,
  }
  if snapshot then opts.snapshot = nil end

  local sync_file = S.CACHE .. "/calendar/sync.json"
  local sync_mtime = 0

  local function refresh_data()
    local now = os.time()
    local today = day_start(now)
    local list = C.upcoming({ cache_only = true, days = 14, now = now })
    local filtered = {}
    for _, ev in ipairs(list) do
      if event_end(ev) >= now - 3600 then
        filtered[#filtered + 1] = ev
      end
    end
    state.events = filtered
    state.mail = C.mail_summary({ cache_only = true })
    state.has_calendars = C.has_calendars()
    state.today = today
    if state.selected > #state.events then state.selected = #state.events end
    if state.scroll > #state.events then state.scroll = 0 end
  end

  local function sync_running()
    return C.sync_running()
  end

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function start_sync()
    local sync_bin = S.ROOT .. "/bin/signal-de-calendar"
    U.mkdir(S.CACHE .. "/calendar")
    if not sync_running() then
      U.spawn_detached(U.shell_quote(sync_bin) .. " --sync")
    end
    state.syncing = true
  end

  local function open_accounts()
    local cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " " .. U.shell_quote("accounts")
    U.spawn_detached(cmd)
    finish()
  end

  local function hit_at(x, y)
    for _, h in ipairs(state.hits) do
      if UIKit.point_in(h, x, y) then return h end
    end
    return nil
  end

  local function clamp_scroll(visible)
    local n = #state.events
    if n == 0 then state.scroll = 0; return end
    if state.selected < state.scroll + 1 then state.scroll = state.selected - 1
    elseif state.selected > state.scroll + visible then state.scroll = state.selected - visible end
    state.scroll = math.max(0, math.min(math.max(0, n - visible), state.scroll))
  end

  local function build_layout(cr)
    local L = { hits = {}, x = panel_x }
    local inner_w = panel_w - 2 * padding
    local x = panel_x + padding
    local y = panel_top + padding
    local now = os.time()
    local now_t = os.date("*t", now)

    -- Header: month + refresh.
    local month_text = os.date("%B %Y", now)
    local title_layout, title_w, title_h = layout_text(cr, month_text, desc_label, inner_w - gap * 3)
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    local refresh_size = math.max(gap * 2, math.floor(base_font * 96 / 72 * 2.0))
    local refresh_rect = {
      x = panel_x + panel_w - padding - refresh_size,
      y = y + math.floor((title_h - refresh_size) / 2),
      w = refresh_size, h = refresh_size, kind = "refresh",
    }
    L.refresh = refresh_rect
    L.hits[#L.hits + 1] = refresh_rect
    y = y + title_h + tight

    local subtitle_text = os.date(long_date_pattern, now)
    local sub_layout, _, sub_h = layout_text(cr, subtitle_text, desc_sub, inner_w)
    L.subtitle = { layout = sub_layout, x = x, y = y, h = sub_h }
    y = y + sub_h + gap

    -- Month calendar grid (weekday order follows Date & Time settings).
    -- Square cells give dates balanced horizontal/vertical spacing.
    local cell_w = math.floor(inner_w / 7)
    local cell_h = cell_w
    local grid_w = cell_w * 7
    local gx = x + math.floor((inner_w - grid_w) / 2)
    local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_text)
    local weekday_h = math.max(sample_h, math.floor(cell_h * 0.42 + 0.5))
    L.weekday_cells = {}
    for i, name in ipairs(weekday_names) do
      local wl, _, wh = layout_text(cr, name, desc_sub)
      L.weekday_cells[i] = {
        layout = wl, x = gx + (i - 1) * cell_w,
        y = y + math.floor((weekday_h - wh) / 2), w = cell_w, h = wh,
      }
    end
    y = y + weekday_h
    local first_epoch = os.time({ year = now_t.year, month = now_t.month, day = 1, hour = 12 })
    local first_t = os.date("*t", first_epoch)
    local first_col = DT.first_day_offset(first_t.wday, dt_conf.week_start)
    local last_epoch = os.time({ year = now_t.year, month = now_t.month + 1, day = 0, hour = 12 })
    local days_in_month = os.date("*t", last_epoch).day
    local rows = math.ceil((first_col + days_in_month) / 7)
    local event_days = {}
    for _, ev in ipairs(state.events) do
      local d = os.date("*t", ev.start)
      if d.year == now_t.year and d.month == now_t.month then event_days[d.day] = true end
    end
    L.day_cells = {}
    local dig_font = UIKit.make_desc(t.font, base_font, false)
    for day = 1, days_in_month do
      local idx = first_col + day - 1
      local col = idx % 7
      local row = math.floor(idx / 7)
      local cx = gx + col * cell_w
      local cy = y + row * cell_h
      local layout, w, h = layout_text(cr, tostring(day), dig_font)
      L.day_cells[day] = {
        layout = layout, w = w, h = h,
        cx = cx + math.floor(cell_w / 2), cy = cy + math.floor(cell_h / 2),
        cell_w = cell_w, cell_h = cell_h,
        today = day == now_t.day, has_events = event_days[day] == true,
      }
    end
    y = y + rows * cell_h + gap

    L.divider_y = y
    y = y + gap

    -- Upcoming events.
    local up_layout, _, up_h = layout_text(cr, "Upcoming", desc_label, inner_w)
    L.upcoming = { layout = up_layout, x = x, y = y, h = up_h }
    y = y + up_h + gap

    local adv_btn_h = math.max(30, math.floor(button_padding_v * 2 + base_font * 96 / 72 * 1.25))
    local _, sample_h2, _, sub_h2, row_h =
      UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
    local row_gap = gap
    local row_step = row_h + row_gap
    local reserving_mail = #state.mail > 0
    local mail_h = 0
    if reserving_mail then
      local mh = sample_h2 + tight * 2 + #state.mail * (sample_h2 + tight)
      mail_h = gap + mh + gap
    end
    local remaining = max_panel_h - (y - panel_top) - padding - gap - adv_btn_h - mail_h
    local max_visible = math.max(2, math.min(7, math.floor(remaining / row_step)))
    local visible_count = math.min(#state.events, max_visible)
    clamp_scroll(visible_count)
    L.visible_count = visible_count
    L.row_step = row_step
    L.rows = {}

    if state.loading then
      local ml, _, mh = layout_text(cr, "Loading events…", desc_text, inner_w)
      L.empty = { layout = ml, x = x, y = y, h = mh }
      y = y + mh
    elseif #state.events == 0 then
      local msg = C.events_placeholder(state.syncing, state.has_calendars)
      local ml, _, mh = layout_text(cr, msg, desc_text, inner_w)
      L.empty = { layout = ml, x = x, y = y, h = mh }
      y = y + mh
    else
      local day_col_w = 0
      for i = 1, math.min(#state.events, 12) do
        local ev = state.events[i]
        local dl, dw = layout_text(cr, event_heading(ev, state.today, short_date_pattern), desc_title)
        day_col_w = math.max(day_col_w, dw)
        local tl, tw = layout_text(cr, event_time_label(ev, time_pattern), desc_sub)
        day_col_w = math.max(day_col_w, tw)
      end
      day_col_w = math.max(day_col_w, 52)
      L.day_col_w = day_col_w
      for vi = 1, visible_count do
        local idx = state.scroll + vi
        local ev = state.events[idx]
        if ev then
          local row = {
            x = x, y = y + (vi - 1) * row_step, w = inner_w, h = row_h,
            kind = "event", event = ev, index = idx,
          }
          L.rows[#L.rows + 1] = row
          L.hits[#L.hits + 1] = row
        end
      end
      y = y + visible_count * row_step - row_gap
      if #state.events > visible_count then
        local sb_w = math.max(2, math.floor(spacing / 4 + 0.5))
        L.scrollbar = {
          x = panel_x + panel_w - padding - sb_w, w = sb_w,
          y = L.rows[1].y, h = visible_count * row_step - row_gap,
        }
      end
    end

    y = y + gap
    if #state.mail > 0 then
      local mail_label, _, mail_label_h = layout_text(cr, "Mail", desc_label, inner_w)
      L.mail_label = { layout = mail_label, x = x, y = y, h = mail_label_h }
      y = y + mail_label_h + tight
      L.mail_rows = {}
      for _, acc in ipairs(state.mail) do
        local name = acc.name ~= "" and acc.name or acc.email
        if name == "" then name = acc.host end
        local detail = C.mail_status_text(acc, state.syncing)
        local text = name .. " · " .. detail
        local tl, tw, th = layout_text(cr, text, desc_text, inner_w)
        L.mail_rows[#L.mail_rows + 1] = { layout = tl, x = x, y = y, h = th }
        y = y + th + tight
      end
      y = y - tight + gap
    end

    local adv_layout, adv_w = layout_text(cr, "Manage Accounts", desc_text)
    local advanced = {
      x = x, y = y, w = inner_w, h = adv_btn_h, kind = "accounts",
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

    UIKit.draw_panel(cr, L.x, L.panel_rect.y, L.panel_rect.w, L.panel_rect.h, corner, t)
    UIKit.draw_text(cr, L.title.layout, L.title.x, L.title.y, t.fg, 1)
    UIKit.draw_text(cr, L.subtitle.layout, L.subtitle.x, L.subtitle.y, t.muted, 1)

    local rh = L.refresh
    local rh_hover = UIKit.point_in(rh, state.pointer.x, state.pointer.y)
    Icons.draw_centered(cr, "\u{e5d5}", math.floor(rh.x + rh.w / 2), math.floor(rh.y + rh.h / 2),
      desc_icon_small, (rh_hover or state.syncing) and t.accent or t.muted, 1)

    -- Weekday headers.
    for _, wc in ipairs(L.weekday_cells) do
      local lw, _ = wc.layout:get_pixel_size()
      UIKit.draw_text(cr, wc.layout,
        wc.x + math.floor((wc.w - lw) / 2), wc.y, t.muted, 1)
    end

    -- Month day cells.
    for day, cell in pairs(L.day_cells) do
      local cx, cy = cell.cx, cell.cy
      if cell.today then
        local tile = math.max(24, math.floor(cell.cell_w * 0.72))
        local tile_r = math.max(2, math.min(corner, math.floor(tile / 4)))
        cr:new_path()
        UIKit.rounded_rect(cr, cx - math.floor(tile / 2),
          cy - math.floor(tile / 2), tile, tile, tile_r)
        UIKit.set_color(cr, t.accent, 1)
        cr:fill()
      end
      UIKit.draw_text(cr, cell.layout,
        cx - math.floor(cell.w / 2), cy - math.floor(cell.h / 2),
        cell.today and t.accent_fg or t.fg, 1)
      if cell.has_events and not cell.today then
        cr:new_path()
        cr:arc(cx, cy + math.floor(cell.h / 2 + 4), 2, 0, 2 * math.pi)
        UIKit.set_color(cr, t.accent, 1)
        cr:fill()
      end
    end

    UIKit.draw_divider(cr, L.x, panel_x + panel_w - padding, L.divider_y, t)
    UIKit.draw_text(cr, L.upcoming.layout, L.upcoming.x, L.upcoming.y, t.fg, 1)

    if L.empty then
      UIKit.draw_text(cr, L.empty.layout, L.empty.x, L.empty.y, t.muted, 1)
    end
    if L.rows then
      local _, sub_sample_h, _, _, _ = UIKit.measure_row(cr, desc_text, desc_sub, tight, button_padding)
      for _, row in ipairs(L.rows) do
        local ev = row.event
        local hover = UIKit.point_in(row, state.pointer.x, state.pointer.y)
        local selected = row.index == state.selected
        if hover or selected then UIKit.draw_row_highlight(cr, row, t, corner) end
        local title_layout, _, title_h =
          layout_text(cr, event_heading(ev, state.today, short_date_pattern), desc_title, L.day_col_w)
        local time_layout = layout_text(cr, event_time_label(ev, time_pattern), desc_sub, L.day_col_w)
        local text_x = row.x + button_padding + L.day_col_w + gap
        local text_w = math.max(40, row.x + row.w - button_padding - text_x)
        local ev_layout, _, ev_h = layout_text(cr, ev.summary or "Event", desc_title, text_w)
        local sub_text = event_subtitle(ev)
        local sub_layout, _, sub_h = layout_text(cr, sub_text, desc_sub, text_w)
        local content_h = math.max(title_h + tight + sub_sample_h, ev_h + (sub_text ~= "" and (tight + sub_h) or 0))
        local base_y = row.y + math.floor((row.h - content_h) / 2)
        UIKit.draw_text(cr, title_layout, row.x + button_padding, base_y, t.fg, 1)
        UIKit.draw_text(cr, time_layout, row.x + button_padding, base_y + title_h + tight,
          (hover or selected) and t.accent or t.muted, 1)
        UIKit.draw_text(cr, ev_layout, text_x, base_y, t.fg, 1)
        if sub_text ~= "" then
          UIKit.draw_text(cr, sub_layout, text_x, base_y + ev_h + tight,
            (hover or selected) and t.accent or t.muted, 1)
        end
      end
      if L.scrollbar then
        local n = #state.events
        local vc = L.visible_count
        UIKit.draw_scrollbar(cr, L.scrollbar, t, state.scroll, math.max(1, n - vc), vc, n)
      end
    end

    if L.mail_label then
      UIKit.draw_text(cr, L.mail_label.layout, L.mail_label.x, L.mail_label.y, t.fg, 1)
      for _, mr in ipairs(L.mail_rows or {}) do
        UIKit.draw_text(cr, mr.layout, mr.x, mr.y, t.fg, 1)
      end
    end

    if L.advanced then
      local b = L.advanced
      UIKit.draw_button(cr, b, b.layout, t, corner,
        UIKit.point_in(b, state.pointer.x, state.pointer.y))
    end
    return true
  end

  area.on_draw = draw

  local function handle_click(x, y)
    if not state.panel or not UIKit.point_in(state.panel, x, y) then
      finish()
      return true
    end
    local hit = hit_at(x, y)
    if not hit then return true end
    if hit.kind == "refresh" then
      start_sync()
      refresh_data()
      area:queue_draw()
    elseif hit.kind == "accounts" then
      open_accounts()
    elseif hit.kind == "event" then
      state.selected = hit.index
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
  area.on_scroll_event = function(_, event)
    if #state.events == 0 then return true end
    local ds = tostring(event.direction)
    local dy = 0
    if event.direction == 0 or ds == "UP" then dy = -1
    elseif event.direction == 1 or ds == "DOWN" then dy = 1
    elseif event.direction == 4 or ds == "SMOOTH" then
      local v = tonumber(event.delta_y) or 0
      if v < 0 then dy = -1 elseif v > 0 then dy = 1 end
    end
    if dy ~= 0 then
      state.selected = math.max(0, math.min(#state.events, state.selected + dy))
      area:queue_draw()
    end
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      finish(); return true
    elseif k == Gdk.KEY_r then
      start_sync(); refresh_data(); area:queue_draw(); return true
    elseif k == Gdk.KEY_Down or k == Gdk.KEY_j then
      state.selected = math.min(#state.events, state.selected + 1)
      area:queue_draw(); return true
    elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
      state.selected = math.max(0, state.selected - 1)
      area:queue_draw(); return true
    elseif k == Gdk.KEY_Page_Down then
      state.selected = math.min(#state.events, state.selected + 5)
      area:queue_draw(); return true
    elseif k == Gdk.KEY_Page_Up then
      state.selected = math.max(0, state.selected - 5)
      area:queue_draw(); return true
    elseif k == Gdk.KEY_Home then
      state.selected = #state.events > 0 and 1 or 0
      area:queue_draw(); return true
    elseif k == Gdk.KEY_End then
      state.selected = #state.events
      area:queue_draw(); return true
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

  -- The CLI prefetches cached events before GTK loads; fall back to loading
  -- after paint if none was supplied, then schedule a stale sync.
  UIKit.after_present(function()
    if closing then return end
    sync_mtime = mtime(sync_file)
    if state.loading then
      refresh_data()
      state.loading = false
    end
    area:queue_draw()
    if opts.auto_sync ~= false and not state.syncing then
      UIKit.after_present(function()
        if closing then return end
        local ok_sync, syncing = pcall(C.spawn_sync_if_needed)
        if ok_sync and syncing then
          state.syncing = true
          area:queue_draw()
        end
      end)
    end
  end)

  -- Refresh cache view when the background sync finishes.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 500, function()
    if closing or state.loading then return true end
    local mt = mtime(sync_file)
    local running = sync_running()
    if mt ~= sync_mtime then
      sync_mtime = mt
      state.syncing = false
      refresh_data()
      area:queue_draw()
    elseif state.syncing and not running then
      state.syncing = false
      refresh_data()
      area:queue_draw()
    end
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
end

return M
