-- Wallz wallpaper browser window (Settings -> Theme -> Install wallpapers).
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local Pango = lgi.require("Pango", "1.0")
local GtkLayerShell = lgi.require("GtkLayerShell", "0.1")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local WP = require("signal.wallpapers")
local Wallz = require("signal.wallz")
local UIKit = require("signal.uikit")
local Fade = require("signal.fade")
local Style = require("settings.style")

local M = {}

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text

local GRID_W = 960
local GAP = 18
local COLS = 3
local CELL_W = math.floor((GRID_W - GAP * (COLS - 1)) / COLS)
local THUMB_H = math.floor(CELL_W * 9 / 16 + 0.5)
local LABEL_H = 24
local CARD_H = THUMB_H + 8 + LABEL_H
local ROW_H = CARD_H + GAP
local HEADER_H = 30
local THUMB_W = 480
local THUMB_PIX_H = 270

local browser_provider = nil
local function install_browser_css(t)
  local screen = Gdk.Screen.get_default()
  if not screen then return end
  if not browser_provider then
    browser_provider = Gtk.CssProvider()
    if Gtk.STYLE_PROVIDER_PRIORITY_USER then
      Gtk.StyleContext.add_provider_for_screen(screen, browser_provider,
        Gtk.STYLE_PROVIDER_PRIORITY_USER)
    else
      Gtk.StyleContext.add_provider_for_screen(screen, browser_provider,
        Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    end
  end
  local css = Style.css_for(t)
  pcall(function() browser_provider:load_from_data(css, #css) end)
end

local function build_layout(groups)
  local elements = {}
  local cells = {}
  local y = 0
  for _, group in ipairs(groups) do
    elements[#elements + 1] = {
      kind = "header", title = group.name, count = #group.images,
      y = y, h = HEADER_H,
    }
    y = y + HEADER_H + 8
    local images = group.images
    for i = 1, #images, COLS do
      for col = 0, COLS - 1 do
        local image = images[i + col]
        if image then
          local cell = {
            kind = "cell",
            path = image.path,
            name = image.name,
            folder = image.folder,
            x = col * (CELL_W + GAP),
            y = y,
            w = CELL_W,
            h = CARD_H,
          }
          elements[#elements + 1] = cell
          cells[#cells + 1] = cell
        end
      end
      y = y + ROW_H
    end
    y = y + GAP
  end
  return elements, cells, math.max(y, 1)
end

function M.open(opts)
  opts = opts or {}
  local parent = opts.parent
  local t = T.load()
  install_browser_css(t)
  local m = UIKit.metrics(t)
  local spacing = m.spacing
  local padding = m.padding
  local corner = m.corner
  local base = m.base_font

  local all_groups = Wallz.catalog()
  local installed = {}
  for _, path in ipairs(WP.list("")) do
    local base = tostring(path):match("([^/]+)$") or ""
    local hash = base:match("^([0-9a-fA-F]+)%.[^.]+$")
    if hash then installed[hash:lower()] = true end
  end
  local hashes = Wallz.hash_index()
  local base_groups = {}
  for _, group in ipairs(all_groups) do
    local kept = {}
    for _, image in ipairs(group.images) do
      local hash = hashes[image.rel]
      if not (hash and installed[hash]) then
        kept[#kept + 1] = image
      end
    end
    if #kept > 0 then
      base_groups[#base_groups + 1] = { name = group.name, images = kept }
    end
  end
  local source_missing = #all_groups == 0
  local all_installed = not source_missing and #base_groups == 0

  -- Token-based fuzzy match (same logic as Settings' searchable_match): each
  -- whitespace-separated token must appear in order in the name/folder.
  local function matches(query, image)
    query = tostring(query or ""):lower():match("^%s*(.-)%s*$")
    if query == "" then return true end
    local hay = ((image.name or "") .. " " .. (image.folder or "")):lower()
    for tok in query:gmatch("%S+") do
      local pos = 1
      for i = 1, #tok do
        local found = hay:find(tok:sub(i, i), pos, true)
        if not found then return false end
        pos = found + 1
      end
    end
    return true
  end

  local elements, cells, content_h = {}, {}, 0

  -- The installer is a layer-shell overlay in the same "signal-de-wallpapers"
  -- namespace as the selector (kept above the central blur mask by Niri), so it
  -- stays focusable and usable when opened from the active selector overlay.
  -- It renders as a full-screen transparent surface with a centered panel so
  -- clicks outside the panel are swallowed instead of reaching windows below.
  local screen = Gdk.Screen.get_default()
  local monitor = UIKit.primary_monitor()
  local screen_w, screen_h = 1920, 1080
  if monitor then
    local ok_g, geo = pcall(function() return monitor:get_geometry() end)
    if ok_g and geo and (geo.width or 0) > 0 and (geo.height or 0) > 0 then
      screen_w, screen_h = geo.width, geo.height
    end
  end
  local panel_w = math.min(1024, math.max(480, screen_w - 2 * padding))
  local panel_h = math.min(820, math.max(360, screen_h - 2 * padding))
  local owns_mask = opts.owns_mask == true
  if owns_mask then pcall(Fade.blur_mask_in) end

  local win = Gtk.Window({
    title = "Install wallpapers",
    type = Gtk.WindowType.TOPLEVEL,
  })
  win:set_decorated(false)
  win:set_app_paintable(true)
  if screen then
    local visual = screen:get_rgba_visual()
    if visual then win:set_visual(visual) end
  end
  GtkLayerShell.init_for_window(win)
  GtkLayerShell.set_namespace(win, "signal-de-wallpapers")
  GtkLayerShell.set_layer(win, GtkLayerShell.Layer.OVERLAY)
  GtkLayerShell.set_keyboard_mode(win, GtkLayerShell.KeyboardMode.EXCLUSIVE)
  GtkLayerShell.set_exclusive_zone(win, -1)
  if monitor then
    pcall(function() GtkLayerShell.set_monitor(win, monitor) end)
  end
  for _, edge in ipairs({
    GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT,
    GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM,
  }) do
    GtkLayerShell.set_anchor(win, edge, true)
  end
  win:get_style_context():add_class("sig-layer-window")
  if parent and parent.get_application then
    local app = parent:get_application()
    if app then pcall(function() win:set_application(app) end) end
  end

  local overlay = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL })
  overlay:get_style_context():add_class("sig-layer-root")
  overlay:set_hexpand(true)
  overlay:set_vexpand(true)
  overlay:set_halign(Gtk.Align.FILL)
  overlay:set_valign(Gtk.Align.FILL)
  win:add(overlay)

  local panel = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 0 })
  panel:get_style_context():add_class("sig-layer-panel")
  panel:set_halign(Gtk.Align.CENTER)
  panel:set_valign(Gtk.Align.CENTER)
  panel:set_size_request(panel_w, panel_h)
  overlay:pack_start(panel, true, true, 0)

  local hb = Gtk.HeaderBar({ show_close_button = false })
  local title = Gtk.Label({ label = "Install wallpapers" })
  title:get_style_context():add_class("sig-title")
  hb:set_custom_title(title)
  panel:pack_start(hb, false, false, 0)

  local root = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = spacing })
  root:set_hexpand(true)
  root:set_vexpand(true)
  root:set_margin_start(padding)
  root:set_margin_end(padding)
  root:set_margin_top(padding)
  root:set_margin_bottom(padding)
  panel:pack_start(root, true, true, 0)

  local intro = Gtk.Label({
    label = all_installed
      and "All Wallz wallpapers are already installed."
      or (source_missing and "Wallz wallpaper collection is not installed."
        or "Select wallpapers to install into your library."),
  })
  intro:set_xalign(0)
  intro:get_style_context():add_class("sig-help")
  root:pack_start(intro, false, false, 0)

  local search = Gtk.Entry()
  search:get_style_context():add_class("sig-picker-search")
  search:set_placeholder_text("Filter wallpapers…")
  search:set_hexpand(true)
  search:set_icon_from_icon_name(Gtk.EntryIconPosition.PRIMARY, "edit-find-symbolic")
  root:pack_start(search, false, false, 0)

  local body = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = spacing })
  body:set_hexpand(true)
  body:set_vexpand(true)
  root:pack_start(body, true, true, 0)

  local area = Gtk.DrawingArea()
  area:set_hexpand(true)
  area:set_vexpand(true)
  area:set_can_focus(true)
  for _, mask in ipairs({
    "BUTTON_PRESS_MASK", "POINTER_MOTION_MASK", "LEAVE_NOTIFY_MASK",
    "SCROLL_MASK", "SMOOTH_SCROLL_MASK", "KEY_PRESS_MASK",
  }) do
    pcall(function() area:add_events(Gdk.EventMask[mask]) end)
  end
  body:pack_start(area, true, true, 0)

  local adj = Gtk.Adjustment({
    lower = 0,
    upper = content_h,
    page_size = 520,
    step_increment = 80,
    page_increment = 480,
    value = 0,
  })
  local scroll = Gtk.Scrollbar({
    orientation = Gtk.Orientation.VERTICAL,
    adjustment = adj,
  })
  scroll:get_style_context():add_class("sig-scrollbar")
  scroll:set_can_focus(false)
  body:pack_start(scroll, false, false, 0)

  local footer = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = spacing })
  footer:set_hexpand(true)
  root:pack_start(footer, false, false, 0)

  local status = Gtk.Label({ label = "Select wallpapers to install" })
  status:set_xalign(0)
  status:set_hexpand(true)
  status:get_style_context():add_class("sig-help")
  footer:pack_start(status, true, true, 0)

  local close_btn = Gtk.Button({ label = "Close" })
  close_btn:get_style_context():add_class("sig-action")
  footer:pack_start(close_btn, false, false, 0)

  -- Fallback for images outside the Wallz collection, to the left of Install.
  -- The file is copied into the hidden wallpaper library via WP.add (never
  -- referenced in place from its original disk location).
  local from_file_btn = Gtk.Button({ label = "From File" })
  from_file_btn:get_style_context():add_class("sig-action")
  footer:pack_start(from_file_btn, false, false, 0)

  local install_btn = Gtk.Button({ label = "Install selected" })
  install_btn:get_style_context():add_class("sig-action")
  install_btn:get_style_context():add_class("sig-primary")
  install_btn:set_sensitive(false)
  footer:pack_start(install_btn, false, false, 0)

  local desc_header = make_desc(t.font, base * 1.1, true)
  local desc_label = make_desc(t.font, base * 0.95, false)
  local desc_empty = make_desc(t.font, base, false)

  local selected = {}
  local selected_order = {}
  local selected_count = 0
  local thumbs = {}
  local hit_cells = {}
  local hover_path = nil
  local focus = 0 -- 1-based index into `cells` (keyboard focus)
  local area_focused = false
  local view_h = 520
  local closing = false
  local picker_active = false
  local picker_poll_id = nil
  local picker_result_file = S.CACHE .. "/wallpaper-browser-pick.result"
  local picker_ready_file = S.CACHE .. "/wallpaper-browser-pick.ready"
  local picker_pid_file = S.CACHE .. "/wallpaper-browser-pick.pid"
  local empty = false
  local search_active = false

  local function update_footer()
    if selected_count == 0 then
      status:set_text(source_missing and "Wallz wallpaper collection is not available"
        or (all_installed and "All Wallz wallpapers are already installed"
          or "Select wallpapers to install"))
      install_btn:set_label("Install selected")
      install_btn:set_sensitive(false)
    else
      status:set_text(tostring(selected_count) .. " selected")
      install_btn:set_label("Install selected (" .. tostring(selected_count) .. ")")
      install_btn:set_sensitive(true)
    end
  end
  update_footer()

  local function load_thumb(path, cache)
    local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file, cache)
    thumbs[path] = (ok and pb) and pb or false
    return thumbs[path] or nil
  end

  local function clamp_scroll(v)
    local maxv = math.max(0, content_h - view_h)
    return math.max(0, math.min(maxv, v))
  end

  local function draw_check(cr, cx, cy, r, fg)
    cr:new_path()
    cr:arc(cx, cy, r, 0, 2 * math.pi)
    set_color(cr, t.accent, 1)
    cr:fill()
    cr:new_path()
    cr:set_line_width(math.max(2, r * 0.25))
    set_color(cr, fg or t.accent_fg, 1)
    cr:move_to(cx - r * 0.42, cy + 0.02 * r)
    cr:line_to(cx - r * 0.10, cy + r * 0.34)
    cr:line_to(cx + r * 0.46, cy - r * 0.32)
    cr:stroke()
  end

  local function draw(_, cr)
    local alloc = area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    view_h = H
    local bg_r, bg_g, bg_b = UIKit.hex_rgb(t.bg or "#121315")
    cr:set_source_rgb(bg_r, bg_g, bg_b)
    cr:rectangle(0, 0, W, H)
    cr:fill()
    hit_cells = {}
    if empty then
      local message
      if source_missing then
        message = "Wallz wallpaper collection is not installed.\nRun Update Signal or ./signal update first."
      elseif search_active then
        message = "No wallpapers match your search."
      else
        message = "All Wallz wallpapers are already installed."
      end
      local layout, ew, eh = layout_text(cr,
        message, desc_empty, math.max(120, W - 40))
      draw_text(cr, layout, math.floor((W - ew) / 2),
        math.floor((H - eh) / 2), t.muted, 1)
      return true
    end
    local view = adj:get_value()
    local origin_x = math.floor((W - GRID_W) / 2)
    if origin_x < 0 then origin_x = 0 end
    for _, el in ipairs(elements) do
      if el.y + el.h >= view - 24 and el.y <= view + H + 24 then
        local y = el.y - view
        if el.kind == "header" then
          local layout, tw, th = layout_text(cr, el.title, desc_header,
            GRID_W - 140)
          draw_text(cr, layout, origin_x, y + math.floor((HEADER_H - th) / 2),
            t.fg, 1)
          local count_layout = layout_text(cr,
            tostring(el.count) .. (el.count == 1 and " wallpaper" or " wallpapers"),
            desc_label, 120)
          draw_text(cr, count_layout, origin_x + GRID_W - 120,
            y + math.floor((HEADER_H - th) / 2), t.muted, 1)
        else
          local x = origin_x + el.x
          local thumb_y = y
          local is_sel = selected[el.path] == true
          local is_hover = hover_path == el.path
          local is_focus = focus > 0 and cells[focus] and cells[focus].path == el.path
          cr:new_path()
          rounded_rect(cr, x, thumb_y, CELL_W, THUMB_H, corner)
          set_color(cr, t.surface_alt, 1)
          cr:fill()
          local cache = Wallz.thumb_path(el.path, THUMB_W, THUMB_PIX_H)
          local pb = thumbs[el.path]
          if pb == nil and U.exists(cache) then
            pb = load_thumb(el.path, cache)
          end
          cr:save()
          cr:new_path()
          rounded_rect(cr, x, thumb_y, CELL_W, THUMB_H, corner)
          cr:clip()
          if pb then
            local pw, ph = pb:get_width(), pb:get_height()
            local sc = math.max(CELL_W / pw, THUMB_H / ph)
            local dw, dh = pw * sc, ph * sc
            cr:translate(x + (CELL_W - dw) / 2, thumb_y + (THUMB_H - dh) / 2)
            cr:scale(sc, sc)
            Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
            cr:paint()
          else
            local loading_layout, lw, lh = layout_text(cr, "No preview", desc_label,
              CELL_W - 16)
            draw_text(cr, loading_layout,
              math.floor(x + (CELL_W - lw) / 2),
              math.floor(thumb_y + (THUMB_H - lh) / 2), t.muted, 1)
          end
          cr:restore()
          cr:new_path()
          rounded_rect(cr, x + 0.5, thumb_y + 0.5, CELL_W - 1, THUMB_H - 1, corner)
          cr:set_line_width(is_sel and 2 or (is_focus and 2 or 1))
          set_color(cr, is_sel and t.accent or (is_focus and t.accent or (is_hover and t.accent or t.border)),
            is_sel and 1 or (is_focus and 1 or (is_hover and 0.75 or 0.55)))
          cr:stroke()
          if is_sel then
            draw_check(cr, x + CELL_W - 18, thumb_y + 18, 11)
          end
          local label_layout = layout_text(cr,
            tostring(el.name):gsub("%.[^.]+$", ""), desc_label, CELL_W - 8)
          draw_text(cr, label_layout, x + 4, thumb_y + THUMB_H + 7,
            is_sel and t.fg or t.muted, 1)
          hit_cells[#hit_cells + 1] = {
            x = x, y = thumb_y, w = CELL_W, h = CARD_H + 4, path = el.path,
          }
        end
      end
    end
    return true
  end
  area.on_draw = draw

  local install_selected
  local function rebuild()
    if closing then return end
    local q = (search:get_text() or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
    search_active = q ~= ""
    local filtered = {}
    for _, group in ipairs(base_groups) do
      local kept = {}
      for _, image in ipairs(group.images) do
        if matches(q, image) then kept[#kept + 1] = image end
      end
      if #kept > 0 then filtered[#filtered + 1] = { name = group.name, images = kept } end
    end
    elements, cells, content_h = build_layout(filtered)
    empty = #cells == 0
    focus = 0
    adj:set_upper(math.max(content_h, view_h))
    adj:set_page_size(math.max(1, view_h))
    adj:set_value(0)
    area:queue_draw()
  end

  local function refresh()
    if closing then return end
    adj:set_upper(math.max(content_h, view_h))
    adj:set_page_size(math.max(1, view_h))
    adj:set_value(clamp_scroll(adj:get_value()))
    area:queue_draw()
  end

  local function focus_path()
    local cell = cells[focus]
    return cell and cell.path or nil
  end

  local function set_focus(idx)
    local n = #cells
    if n == 0 then focus = 0; return end
    focus = math.max(1, math.min(n, idx))
    local cell = cells[focus]
    if cell then
      local view = adj:get_value()
      if cell.y < view then
        adj:set_value(clamp_scroll(cell.y))
      elseif cell.y + cell.h > view + view_h then
        adj:set_value(clamp_scroll(cell.y + cell.h - view_h))
      end
    end
    area:queue_draw()
  end

  local function move_focus(dx, dy)
    local n = #cells
    if n == 0 then return end
    if focus == 0 then set_focus(1); return end
    local cur = cells[focus]
    if not cur then return end
    if dx ~= 0 then
      -- Same row, adjacent column.
      for i, c in ipairs(cells) do
        if c.y == cur.y and c.x == cur.x + dx * (CELL_W + GAP) then
          set_focus(i)
          return
        end
      end
    else
      -- Same column, closest row above/below (crosses folder headers).
      local best, best_d = nil, math.huge
      for i, c in ipairs(cells) do
        if c.x == cur.x then
          local d = c.y - cur.y
          if (dy > 0 and d > 0 and d < best_d) or
             (dy < 0 and d < 0 and -d < best_d) then
            best_d = d > 0 and d or -d
            best = i
          end
        end
      end
      if best then set_focus(best) end
    end
  end

  local function toggle_focus()
    local p = focus_path()
    if not p then return end
    if selected[p] then
      selected[p] = nil
      selected_count = selected_count - 1
      for i, sp in ipairs(selected_order) do
        if sp == p then table.remove(selected_order, i); break end
      end
    else
      selected[p] = true
      selected_count = selected_count + 1
      selected_order[#selected_order + 1] = p
    end
    update_footer()
    area:queue_draw()
  end

  local function focus_grid()
    if #cells == 0 then return end
    if focus == 0 then focus = 1 end
    area:grab_focus()
    area:queue_draw()
  end

  search.on_changed = rebuild

  area.on_focus_in_event = function()
    area_focused = true
    if focus == 0 and #cells > 0 then
      focus = 1
      area:queue_draw()
    end
    return false
  end
  area.on_focus_out_event = function()
    area_focused = false
    area:queue_draw()
    return false
  end

  area.on_size_allocate = function()
    local alloc = area:get_allocation()
    if alloc and alloc.height > 0 then
      view_h = alloc.height
      refresh()
    end
  end
  adj.on_value_changed = function()
    if not closing then area:queue_draw() end
  end

  area.on_button_press_event = function(_, event)
    local clicked_index = nil
    for _, rect in ipairs(hit_cells) do
      if event.x >= rect.x and event.x <= rect.x + rect.w and
         event.y >= rect.y and event.y <= rect.y + rect.h then
        for i, cell in ipairs(cells) do
          if cell.path == rect.path then clicked_index = i; break end
        end
        if selected[rect.path] then
          selected[rect.path] = nil
          selected_count = selected_count - 1
          for i, p in ipairs(selected_order) do
            if p == rect.path then table.remove(selected_order, i); break end
          end
        else
          selected[rect.path] = true
          selected_count = selected_count + 1
          selected_order[#selected_order + 1] = rect.path
        end
        update_footer()
        break
      end
    end
    -- Clicking moves keyboard focus to the clicked cell without scrolling.
    if clicked_index then focus = clicked_index end
    area:grab_focus()
    area:queue_draw()
    return true
  end

  area.on_motion_notify_event = function(_, event)
    local hovered = nil
    for _, rect in ipairs(hit_cells) do
      if event.x >= rect.x and event.x <= rect.x + rect.w and
         event.y >= rect.y and event.y <= rect.y + rect.h then
        hovered = rect.path
        break
      end
    end
    if hovered ~= hover_path then
      hover_path = hovered
      area:queue_draw()
    end
    return false
  end
  area.on_leave_notify_event = function()
    if hover_path then hover_path = nil; area:queue_draw() end
    return false
  end

  area.on_scroll_event = function(_, event)
    local ds = tostring(event.direction)
    local delta = 0
    if event.direction == 0 or ds == "UP" then
      delta = -1
    elseif event.direction == 1 or ds == "DOWN" then
      delta = 1
    elseif event.direction == 4 or ds == "SMOOTH" then
      delta = tonumber(event.delta_y) or 0
    end
    if delta ~= 0 then
      adj:set_value(clamp_scroll(adj:get_value() + delta * 90))
      area:queue_draw()
    end
    return true
  end

  install_selected = function()
    local order = {}
    for _, p in ipairs(selected_order) do
      if selected[p] then order[#order + 1] = p end
    end
    if #order == 0 then return end
    local installed, errors = {}, {}
    for _, path in ipairs(order) do
      local ok, res = WP.add(path)
      if ok then
        installed[#installed + 1] = res
      else
        errors[#errors + 1] = tostring(res)
      end
    end
    if #errors > 0 then
      status:set_text("Could not install: " .. errors[1])
    end
    if #installed > 0 then
      if opts.on_installed then
        local ok_cb, err_cb = pcall(opts.on_installed, #installed, installed)
        if not ok_cb then
          io.stderr:write("signal-de-settings: wallpaper install callback: " ..
            tostring(err_cb) .. "\n")
        end
      end
      win:destroy()
    end
  end

  local function finish_from_file(path)
    if picker_poll_id then
      pcall(GLib.source_remove, picker_poll_id)
      picker_poll_id = nil
    end
    picker_active = false
    os.remove(picker_result_file)
    os.remove(picker_ready_file)
    os.remove(picker_pid_file)
    if closing then return end
    if path and path ~= "" then
      local ok_add, res = WP.add(path)
      if not ok_add then
        status:set_text("Could not add wallpaper: " .. tostring(res))
        win:show_all()
        win:present()
        area:queue_draw()
        return
      end
      if opts.on_installed then
        local ok_cb, err_cb = pcall(opts.on_installed, 1, { res })
        if not ok_cb then
          io.stderr:write("signal-de-settings: wallpaper install callback: " ..
            tostring(err_cb) .. "\n")
        end
      end
      win:destroy()
      return
    end
    win:show_all()
    win:present()
    GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
      if closing then return false end
      focus_grid()
      area:queue_draw()
      return false
    end)
  end

  local function choose_from_file()
    if picker_active or closing then return end
    local bin = S.ROOT .. "/bin/signal-de-file-picker"
    if not U.exists(bin) then
      status:set_text("File picker is not installed")
      return
    end
    U.mkdir(S.CACHE)
    U.mkdir(S.LOGS)
    os.remove(picker_result_file)
    os.remove(picker_ready_file)
    os.remove(picker_pid_file)
    local inner = "exec " .. U.shell_quote(bin) ..
      " --title " .. U.shell_quote("Add Wallpaper") ..
      " --images" ..
      " --result-file " .. U.shell_quote(picker_result_file) ..
      " --ready-file " .. U.shell_quote(picker_ready_file) ..
      " --pid-file " .. U.shell_quote(picker_pid_file) ..
      " >> " .. U.shell_quote(S.LOGS .. "/file-picker.log") ..
      " 2>&1 < /dev/null"
    os.execute("setsid sh -c " .. U.shell_quote(inner) ..
      " >/dev/null 2>&1 < /dev/null &")
    picker_active = true
    local hidden = false
    local started = GLib.get_monotonic_time()
    picker_poll_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 50, function()
      if closing then
        picker_poll_id = nil
        return false
      end
      if not hidden and U.exists(picker_ready_file) then
        win:hide()
        hidden = true
      end
      if U.exists(picker_result_file) then
        local text = U.read(picker_result_file) or ""
        local first = U.trim(text:match("^[^\n]*") or "")
        picker_poll_id = nil
        finish_from_file(first)
        return false
      end
      local pid = tonumber(U.read(picker_pid_file) or "")
      if pid then
        if not U.exists("/proc/" .. tostring(pid)) then
          picker_poll_id = nil
          finish_from_file(nil)
          return false
        end
      elseif (GLib.get_monotonic_time() - started) / 1000000 > 5 then
        picker_poll_id = nil
        finish_from_file(nil)
        return false
      end
      return true
    end)
  end

  install_btn.on_clicked = function()
    install_selected()
  end
  from_file_btn.on_clicked = function()
    choose_from_file()
  end
  close_btn.on_clicked = function()
    win:destroy()
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape then
      win:destroy()
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      install_selected()
      return true
    elseif k == Gdk.KEY_slash and not search:has_focus() then
      search:grab_focus()
      return true
    elseif area_focused and (k == Gdk.KEY_Left or k == Gdk.KEY_Right or
        k == Gdk.KEY_Up or k == Gdk.KEY_Down or k == Gdk.KEY_space or
        k == Gdk.KEY_Home or k == Gdk.KEY_End) then
      if k == Gdk.KEY_Left then move_focus(-1, 0)
      elseif k == Gdk.KEY_Right then move_focus(1, 0)
      elseif k == Gdk.KEY_Up then move_focus(0, -1)
      elseif k == Gdk.KEY_Down then move_focus(0, 1)
      elseif k == Gdk.KEY_space then toggle_focus()
      elseif k == Gdk.KEY_Home then set_focus(1)
      elseif k == Gdk.KEY_End then set_focus(#cells)
      end
      return true
    elseif area_focused and k == Gdk.KEY_Page_Down then
      adj:set_value(clamp_scroll(adj:get_value() + view_h * 0.85))
      return true
    elseif area_focused and k == Gdk.KEY_Page_Up then
      adj:set_value(clamp_scroll(adj:get_value() - view_h * 0.85))
      return true
    end
    return false
  end

  area.on_key_press_event = function(_, event) return handle_key(event) end
  win.on_key_press_event = function(_, event) return handle_key(event) end

  -- Keep the filter usable by click or [/] while preserving direct grid
  -- keyboard navigation: Down from the filter enters the focused grid.
  search.on_key_press_event = function(_, event)
    local k = event.keyval
    if k == Gdk.KEY_Down then
      focus_grid()
      return true
    elseif k == Gdk.KEY_Escape then
      if (search:get_text() or "") ~= "" then
        search:set_text("")
        focus_grid()
      else
        win:destroy()
      end
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      install_selected()
      return true
    elseif k == Gdk.KEY_Page_Down then
      adj:set_value(clamp_scroll(adj:get_value() + view_h * 0.85))
      return true
    elseif k == Gdk.KEY_Page_Up then
      adj:set_value(clamp_scroll(adj:get_value() - view_h * 0.85))
      return true
    end
    return false
  end

  win.on_destroy = function()
    closing = true
    if picker_poll_id then
      pcall(GLib.source_remove, picker_poll_id)
      picker_poll_id = nil
    end
    os.remove(picker_result_file)
    os.remove(picker_ready_file)
    os.remove(picker_pid_file)
    if owns_mask then pcall(Fade.blur_mask_out) end
    if parent then
      GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
        if parent and parent.present then
          pcall(function() parent:present() end)
        end
        return false
      end)
    end
    if opts.on_close then pcall(opts.on_close) end
  end

  win:show_all()
  rebuild()
  GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
    if closing then return false end
    focus_grid()
    area:queue_draw()
    return false
  end)
  return win
end

return M
