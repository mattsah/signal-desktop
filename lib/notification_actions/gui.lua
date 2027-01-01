-- Floating notification action menu opened by right-clicking a mako
-- notification. Lists the notification's explicit actions plus an always-
-- available "Dismiss" using the same visual language as the power menu: a
-- compositor-blurred scrim, a full-width centered panel, an app-name title,
-- and icon rows.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")

local U = require("signal.util")
local T = require("signal.theme")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

-- opts: id (mako notification id), app_name, summary, body,
--       items { {key=, title=, glyph=} | {dismiss=, glyph=} }.
function M.run(opts)
  UIKit.init_app("signal-de-notification-actions", "Notification action")

  local t = T.load()
  -- Backdrop surface: compositor-blurred desktop plus a dark scrim, matching
  -- the power menu.
  local backdrop_surface = UIKit.create_surface({
    title = "Notification action backdrop",
    namespace = "signal-de-notification-actions-backdrop",
    keyboard = false,
    can_focus = false,
    events = {},
  })
  local backdrop_area = backdrop_surface.area
  local surface = UIKit.create_surface({
    title = "Notification action",
    namespace = "signal-de-notification-actions",
    events = { "BUTTON_PRESS", "POINTER_MOTION", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local padding, button_padding = m.padding, m.button_padding
  local corner, base_font = m.corner, m.base_font
  local gap, tight = m.gap, m.tight

  local desc_label = UIKit.make_desc(t.font, base_font, true)
  local desc_title = UIKit.make_desc(t.font, base_font, true)
  local desc_sub = UIKit.make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.5 + 0.5))

  local items = opts.items or {}
  local title_text = (opts.app_name and opts.app_name ~= "") and opts.app_name or "Notification"
  local summary_text = (opts.summary and opts.summary ~= "") and opts.summary or nil
  local body_text = (opts.body and opts.body ~= "") and opts.body or nil

  local panel_w = UIKit.dropdown_width(m, SW)

  local state = {
    selected = 1, -- first action selected by default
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

  local function invoke(item)
    if not item or closing then return end
    if item.dismiss then
      os.execute("makoctl dismiss -n " .. U.shell_quote(tostring(opts.id)) .. " >/dev/null 2>&1")
    else
      os.execute("makoctl invoke -n " .. U.shell_quote(tostring(opts.id)) .. " " ..
        U.shell_quote(item.key) .. " >/dev/null 2>&1")
    end
    finish()
  end

  local function build_layout(cr)
    local L = { hits = {} }
    local inner_w = panel_w - 2 * padding

    local title_layout, _, title_h = UIKit.layout_text(cr, title_text, desc_label, inner_w)
    local summary_layout, summary_h
    if summary_text then
      summary_layout, _, summary_h = UIKit.layout_text(cr, summary_text, desc_title, inner_w)
    end
    local body_layout, body_h
    if body_text then
      body_layout, _, body_h = UIKit.layout_text(cr, body_text, desc_sub, inner_w)
    end

    -- Single-line icon rows with the same padding as the power menu's rows.
    local _, sample_h = UIKit.layout_text(cr, "Ag", desc_title)
    local row_h = sample_h + 2 * button_padding
    local row_gap = gap
    local row_step = row_h + row_gap

    local header_h = title_h
    if summary_layout then header_h = header_h + gap + summary_h end
    if body_layout then header_h = header_h + tight + body_h end
    local total_h = padding + header_h + gap + gap +
      #items * row_h + (#items - 1) * row_gap + padding

    -- Centered window (like the power menu).
    local panel_x = math.floor((SW - panel_w) / 2)
    local panel_y = math.floor((SH - total_h) / 2)
    L.x = panel_x
    L.panel_rect = { x = panel_x, y = panel_y, w = panel_w, h = total_h }
    state.panel = L.panel_rect

    local x = panel_x + padding
    local y = panel_y + padding
    L.title = { layout = title_layout, x = x, y = y, h = title_h }
    y = y + title_h
    if summary_layout then
      y = y + gap
      L.summary = { layout = summary_layout, x = x, y = y, h = summary_h }
      y = y + summary_h
    end
    if body_layout then
      y = y + tight
      L.body = { layout = body_layout, x = x, y = y, h = body_h }
      y = y + body_h
    end
    y = y + gap
    L.divider_y = y
    y = y + gap

    L.sample_h = sample_h
    L.rows = {}
    for i, item in ipairs(items) do
      local row = {
        x = x, y = y + (i - 1) * row_step, w = inner_w, h = row_h,
        kind = "action", item = item, index = i,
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
    if L.summary then UIKit.draw_text(cr, L.summary.layout, L.summary.x, L.summary.y, t.ansi6, 1) end
    if L.body then UIKit.draw_text(cr, L.body.layout, L.body.x, L.body.y, t.muted, 0.85) end
    UIKit.draw_divider(cr, L.x, L.x + panel_w - padding, L.divider_y, t)

    local icon_col = math.max(L.sample_h, button_padding)
    for _, row in ipairs(L.rows) do
      local item = row.item
      local hover = UIKit.point_in(row, state.pointer.x, state.pointer.y)
      local selected = row.index == state.selected
      local active = hover or selected
      if active then UIKit.draw_row_highlight(cr, row, t, corner) end
      Icons.draw_centered(cr, item.glyph,
        math.floor(row.x + button_padding + icon_col / 2),
        math.floor(row.y + row.h / 2),
        desc_icon, active and t.accent or t.muted, 1)

      local text_x = row.x + button_padding + icon_col + gap
      local text_w = math.max(40, row.x + row.w - button_padding - text_x)
      local title_layout, _, title_h = UIKit.layout_text(cr, item.title, desc_title, text_w)
      local title_y = row.y + math.floor((row.h - title_h) / 2)
      UIKit.draw_text(cr, title_layout, text_x, title_y, active and t.accent or t.fg, 1)
    end

    return true
  end

  area.on_draw = draw

  -- Dark scrim over the compositor-blurred desktop, drawn on the backdrop surface.
  backdrop_area.on_draw = function(_, cr)
    local alloc = backdrop_area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)
    cr:set_source_rgba(0, 0, 0, 0.75)
    cr:rectangle(0, 0, W, H)
    cr:fill()
    return true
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
      invoke(hit.item)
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
      state.selected = math.min(#items, state.selected + 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Up or k == Gdk.KEY_k then
      state.selected = math.max(1, state.selected - 1)
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Home then
      state.selected = 1
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_End then
      state.selected = #items
      area:queue_draw()
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      invoke(items[state.selected])
      return true
    end
    return false
  end

  area.on_key_press_event = function(_, event) return handle_key(event) end
  win.on_key_press_event = function(_, event) return handle_key(event) end

  UIKit.present(backdrop_surface, {
    realize = false,
    focus = false,
    is_closing = function() return closing end,
    on_idle = function()
      backdrop_area:queue_draw()
    end,
  })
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
  if backdrop_surface.win then
    backdrop_surface.win:hide()
    backdrop_surface.win:destroy()
  end
end

return M
