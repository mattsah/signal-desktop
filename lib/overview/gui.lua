-- Signal search overlay: a bare GTK3 layer-shell surface (for Wayland layer
-- shell + keyboard focus) with all visuals drawn directly by Cairo/Pango.
-- No GTK widgets or GTK theme styling are visible: padding, spacing and
-- corner radius come straight from ~/.config/signal-de/theme.conf.
local lgi = require("lgi")
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local Gio = lgi.require("Gio", "2.0")
local GLib = lgi.require("GLib", "2.0")
local Pango = lgi.require("Pango", "1.0")
local PangoCairo = lgi.require("PangoCairo", "1.0")
local S = require("signal")
local T = require("signal.theme")
local UI = require("signal.ui")
local Icons = require("signal.icons")
local UIKit = require("signal.uikit")

local M = {}

local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local top_rounded_rect = UIKit.top_rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text

local function dense_subseq(tok, text)
  local pos = 1
  local first, last
  for i = 1, #tok do
    local found = text:find(tok:sub(i, i), pos, true)
    if not found then return nil end
    if not first then first = found end
    last = found
    pos = found + 1
  end
  local span = last - first + 1
  if span > math.floor(#tok * 1.5 + 2) then return nil end
  return span
end

local function score_token(tok, title, subtitle, hay)
  local pos = title:find(tok, 1, true)
  if pos then
    return 80 - pos * 0.5 + (pos == 1 and 40 or 0)
  end
  pos = subtitle:find(tok, 1, true)
  if pos then
    return 55 - pos * 0.5 + (pos == 1 and 15 or 0)
  end
  pos = hay:find(tok, 1, true)
  if pos then return 30 - pos * 0.2 end
  if #tok >= 4 then
    local span = dense_subseq(tok, title)
    if span then return 35 - span * 0.5 end
    span = dense_subseq(tok, subtitle)
    if span then return 22 - span * 0.5 end
    span = dense_subseq(tok, hay)
    if span then return 10 - span * 0.3 end
  end
  return nil
end

local function match_item(query, item)
  local title = (item.title or ""):lower()
  local subtitle = (item.subtitle or ""):lower()
  local hay = item.hay or (title .. " " .. subtitle)
  local score = item.priority or 0
  if query == "" then return score end
  for tok in query:gmatch("%S+") do
    local s = score_token(tok, title, subtitle, hay)
    if not s then return nil end
    score = score + s
  end
  if title:find(query, 1, true) then score = score + 60 end
  return score
end

local function read_query_file(path)
  if not path or path == "" then return nil end
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  if not text then return nil end
  return (text:gsub("[\r\n]+$", ""))
end

function M.run(opts)
  opts = opts or {}
  local groups = opts.groups or {}
  local loading = opts.load_groups ~= nil
  local placeholder_text = opts.placeholder or "Search apps, windows, files…"
  local query_file = opts.query_file
  local initial_query = opts.query or ""
  local file_synced_text = nil
  if query_file then
    local file_text = read_query_file(query_file)
    if file_text then
      initial_query = file_text
      file_synced_text = file_text
    end
  end

  UIKit.init_app("signal-de-overview", "Signal Search")
  local t = T.load()

  -- Every dimension below is derived from the three Layout settings.
  -- Spacing is the gap/margin unit; base Padding is shared with external
  -- apps, while Signal-drawn windows use 2x Padding and controls/rows 1.5x.
  local m = UIKit.metrics(t)
  local gap, tight = m.gap, m.tight
  local pad, button_pad = m.padding, m.button_padding
  local base_padding = m.base_padding
  local corner = m.corner
  local base = m.base_font
  local row_margin_x = gap
  local row_pad_x = button_pad
  local row_pad_y = button_pad
  local inner_gap = tight
  local results_pad_y = gap
  local footer_pad_x = button_pad
  local footer_pad_y = button_pad
  local badge_pad_x = button_pad
  local badge_pad_y = button_pad
  local edge_margin = pad + gap

  -- Result titles and their subtitles share the display size; hierarchy comes
  -- from weight and color rather than shrinking metadata. Launcher/window
  -- search text is 1.25x the interface font (larger than standard, less
  -- oversized than 1.5x).
  local row_size = base * 1.25
  local group_size = math.max(9, math.floor(base * 1.1 + 0.5))
  local desc_main = make_desc(t.font, row_size, false)
  local desc_row_title = make_desc(t.font, row_size, true)
  local desc_row_sub = make_desc(t.font, row_size, false)
  local desc_sub = make_desc(t.font, math.max(8, math.floor(base * 1.0 + 0.5)), false)
  local desc_group = make_desc(t.font, group_size, true)
  local desc_group_count = make_desc(t.font, group_size, false)
  local desc_badge = make_desc(t.font, math.max(8, math.floor(base * 1.0 + 0.5)), false)
  local desc_search_icon = Icons.desc(math.floor(base * 96 / 72 * 2.1 + 0.5))

  -- Icons: app rows use the desktop entry's themed icon (or Mono/Gio lookup
  -- for files/windows); built-in Signal actions use Material Icons glyphs.
  local icon_theme_name = "default"
  pcall(function()
    local resolved = T.icon_theme_name(t)
    if resolved and resolved ~= "" then
      icon_theme_name = resolved
    else
      local name = Gtk.Settings.get_default().gtk_icon_theme_name
      if name and name ~= "" then icon_theme_name = name end
    end
  end)
  local icon_theme = (Gtk.IconTheme.new and Gtk.IconTheme.new()) or
    Gtk.IconTheme.get_default()
  pcall(function() icon_theme:set_custom_theme(icon_theme_name) end)
  local icon_cache = {}
  local icon_theme_stamp = ""
  do
    local marker = S.HOME .. "/.local/share/icons/" .. icon_theme_name ..
      "/.signal-version"
    local f = io.open(marker, "r")
    if f then
      icon_theme_stamp = (f:read("*l") or ""):gsub("[^%w%._-]", "")
      f:close()
    end
  end
  -- Row icons keep the larger ~45px logical size at the default 10pt font even
  -- though row text was reduced; action glyphs use the same box so every row
  -- icon reads at one consistent size. Icon-to-text gap is 2x Spacing.
  local row_icon_size = math.max(28, math.floor(base * 96 / 72 * 3.4 + 0.5))
  local desc_row_icon = Icons.desc(row_icon_size)
  local row_icon_gap = gap * 2
  local U = require("signal.util")
  local icon_disk_dir = S.CACHE .. "/icons"
  local icon_disk_ready = false
  local icon_scale = 1

  local function icon_disk_path(name, px)
    local key = "v2|" .. icon_theme_name .. "|" .. icon_theme_stamp .. "|" ..
      tostring(px) .. "|" .. tostring(icon_scale) .. "|" .. name
    local h = 2166136261
    for i = 1, #key do
      h = ((h ~ key:byte(i)) * 16777619) & 0xffffffff
    end
    return string.format("%s/%08x.png", icon_disk_dir, h)
  end

  local function load_named_icon(name, px)
    if not name or name == "" then return nil end
    local path = icon_disk_path(name, px)
    local okc, cached = pcall(GdkPixbuf.Pixbuf.new_from_file, path)
    if okc and cached then return cached end
    local ok_has, has = pcall(function() return icon_theme:has_icon(name) end)
    if ok_has and has then
      local ok, pb = pcall(function()
        if icon_theme.load_icon_for_scale then
          return icon_theme:load_icon_for_scale(name, px, icon_scale, 0)
        end
        return icon_theme:load_icon(name, math.floor(px * icon_scale + 0.5), 0)
      end)
      if ok and pb then
        if not icon_disk_ready then
          icon_disk_ready = true
          U.mkdir(icon_disk_dir)
        end
        pcall(function() pb:savev(path, "png") end)
        return pb
      end
    end
    return nil
  end

  local function load_file_icon(path, px)
    local ok_dir, is_dir = pcall(function()
      local info = Gio.File.new_for_path(path):query_info(
        "standard::type", Gio.FileQueryInfoFlags.NONE, nil)
      return tostring(info:get_file_type()) == "DIRECTORY"
    end)
    if ok_dir and is_dir then
      return load_named_icon("folder", px) or
        load_named_icon("folder-symbolic", px) or
        load_named_icon("text-x-generic", px)
    end
    local ok_ct, ct = pcall(Gio.content_type_guess, path, nil)
    if ok_ct and ct and ct ~= "" then
      local ok_i, gicon = pcall(Gio.content_type_get_icon, ct)
      if ok_i and gicon then
        local ok_l, info = pcall(function()
          if icon_theme.lookup_by_gicon_for_scale then
            return icon_theme:lookup_by_gicon_for_scale(gicon, px, icon_scale, 0)
          end
          return icon_theme:lookup_by_gicon(gicon, px, 0)
        end)
        if ok_l and info then
          local ok_p, pb = pcall(function() return info:load_icon() end)
          if ok_p and pb then return pb end
        end
      end
    end
    return load_named_icon("text-x-generic", px) or
      load_named_icon("application-octet-stream", px)
  end

  local function resolve_icon(item, px)
    local kind = item.action and item.action.kind or ""
    local icon_spec = item.icon or ""
    local glyph = item.glyph
    local path = kind == "file" and item.action and item.action.path or ""
    local key = table.concat({
      tostring(px), kind, icon_spec, path, tostring(glyph or ""),
    }, "|")
    local cached = icon_cache[key]
    if cached ~= nil then return cached end

    local result = nil
    if icon_spec ~= "" then
      local pb = nil
      if icon_spec:sub(1, 1) == "/" then
        local ok, res = pcall(function()
          local dim = math.max(1, math.floor(px * icon_scale + 0.5))
          return GdkPixbuf.Pixbuf.new_from_file_at_scale(icon_spec, dim, dim, true)
        end)
        if ok then pb = res end
      else
        pb = load_named_icon(icon_spec, px)
      end
      if pb then result = { pb = pb } end
    end
    if not result and kind == "file" and path ~= "" then
      local pb = load_file_icon(path, px)
      if pb then result = { pb = pb } end
    end
    if not result and glyph and glyph ~= "" then
      result = { glyph = glyph }
    end
    if not result and (kind == "app" or kind == "window" or kind == "role") then
      local pb = load_named_icon("application-x-executable", px) or
        load_named_icon("application-default-icon", px)
      if pb then result = { pb = pb } end
    end
    if not result then
      local fallback = "\u{e873}"
      if kind == "app" then fallback = "\u{e5c3}"
      elseif kind == "window" or kind == "window_action" then fallback = "\u{e069}"
      elseif kind == "role" then fallback = "\u{e871}"
      elseif kind == "file" then fallback = "\u{e873}" end
      result = { glyph = fallback }
    end
    icon_cache[key] = result
    return result
  end

  local function draw_item_icon(cr, item, x, y, box, selected)
    local icon = resolve_icon(item, box)
    if icon.pb then
      local pb = icon.pb
      local iw, ih = pb:get_width(), pb:get_height()
      if iw > 0 and ih > 0 then
        local sc = math.min(box / iw, box / ih)
        local dw, dh = iw * sc, ih * sc
        cr:save()
        cr:translate(x + (box - dw) / 2, y + (box - dh) / 2)
        cr:scale(sc, sc)
        Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
        cr:paint()
        cr:restore()
      end
    elseif icon.glyph then
      Icons.draw_centered(cr, icon.glyph,
        math.floor(x + box / 2), math.floor(y + box / 2), desc_row_icon,
        selected and t.accent or t.muted, 1)
    end
  end

  local surface = UIKit.create_surface({
    title = "Signal Search",
    namespace = "signal-de-overview",
    attach = false,
    can_focus = false,
    css = [[
window, entry {
  background-image: none;
  background-color: transparent;
  border: none;
  border-radius: 0;
  box-shadow: none;
  color: transparent;
  caret-color: transparent;
  padding: 0;
  margin: 0;
  min-height: 1px;
  min-width: 1px;
}
]],
  })
  local win, area = surface.win, surface.area
  pcall(function()
    local sf = win:get_scale_factor()
    if sf and sf >= 1 then icon_scale = sf end
  end)

  -- Invisible entry owns text input (IME, key repeat, editing); everything
  -- visible is drawn on the DrawingArea.
  local entry = Gtk.Entry()
  entry:set_opacity(0.0)
  entry:set_size_request(2, 2)
  entry:set_halign(Gtk.Align.START)
  entry:set_valign(Gtk.Align.START)
  entry:set_has_frame(false)
  pcall(function() entry:set_property("select-on-focus", false) end)

  local root = Gtk.Overlay()
  root:add(area)
  root:add_overlay(entry)
  win:add(root)

  local filtered = {}
  local rows = {}
  local row_elements = {}
  local group_items_cache = {}
  local file_refresh_timer = nil
  local selected = 1
  local scroll_y = 0
  local closing = false
  local result_action = nil
  local hit_rows = {}
  local panel_rect = nil
  local caret_on = true
  local reveal_selection = true
  local scroll_state = { max_scroll = 0, row_step = 40 }
  local DEBUG = os.getenv("SIGNAL_OVERVIEW_DEBUG")
  local debug_once = false

  local function finish(action)
    if closing then return end
    closing = true
    result_action = action
    Gtk.main_quit()
  end

  UI.on_close(function() finish(nil) end)

  local function refresh_matches(use_cached_files)
    local raw_query = (entry:get_text() or ""):match("^%s*(.-)%s*$")
    if DEBUG then io.stderr:write("DEBUG query=" .. raw_query .. "\n") end
    local query = raw_query:lower()
    filtered = {}
    rows = {}
    row_elements = {}
    for _, group in ipairs(groups) do
      if not (group.hide_when_empty and raw_query == "") then
        local items
        local is_files = group.id == "files"
        if is_files and use_cached_files then
          items = group_items_cache[group] or {}
        elseif group.fetch then
          local ok_fetch, fetched = pcall(group.fetch, raw_query)
          if ok_fetch and type(fetched) == "table" then
            items = fetched
          else
            items = {}
            if not ok_fetch then
              io.stderr:write("signal-de-overview: file provider failed: " .. tostring(fetched) .. "\n")
            end
          end
          if is_files then group_items_cache[group] = items end
        else
          items = group.items or {}
        end
        local matches = {}
        for i, item in ipairs(items) do
          local score = match_item(query, item)
          if score then matches[#matches + 1] = { item = item, score = score, orig = i } end
        end
        table.sort(matches, function(a, b)
          if a.score ~= b.score then return a.score > b.score end
          return a.orig < b.orig
        end)
        local total = #matches
        if total > 0 then
          local limit = group.limit or 25
          local g = { title = group.title or "", total = total, limit = limit, items = {} }
          for i = 1, math.min(total, limit) do
            g.items[#g.items + 1] = matches[i].item
            rows[#rows + 1] = matches[i].item
          end
          filtered[#filtered + 1] = g
        end
      end
    end
    selected = 1
    scroll_y = 0
    reveal_selection = true
    area:queue_draw()
  end

  local function move_selection(idx)
    if #rows == 0 then return end
    selected = math.max(1, math.min(#rows, idx))
    reveal_selection = true
    area:queue_draw()
  end

  local function cursor_byte_prefix(text, pos)
    if pos <= 0 then return "" end
    if utf8 and utf8.offset then
      local ok, off = pcall(utf8.offset, text, pos + 1)
      if ok then
        if off then return text:sub(1, off - 1) end
        return text
      end
    end
    return text:sub(1, pos)
  end

  local function draw(_, cr)
    local alloc = area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    if DEBUG and not debug_once then
      debug_once = true
      local e_a = entry:get_allocation()
      io.stderr:write(string.format("DEBUG alloc area=%dx%d entry=%dx%d@%d,%d\n",
        W, H, e_a.width, e_a.height, e_a.x, e_a.y))
    end

    -- Backdrop dim
    cr:set_source_rgba(0, 0, 0, 0.28)
    cr:rectangle(0, 0, W, H)
    cr:fill()

    local panel_w = math.min(1024, W - 2 * edge_margin)
    if panel_w < 260 then panel_w = math.max(120, W - 2 * edge_margin) end
    local search_pad_x = button_pad
    local search_pad_y = button_pad
    local icon_gap = gap * 2

    local icon_layout, icon_w, icon_h = Icons.size(cr, "\u{e8b6}", desc_search_icon)
    local query = entry:get_text() or ""
    local placeholder = (query == "")
    local shown_text = placeholder and placeholder_text or query
    local query_max_w = math.max(40, panel_w - 2 * search_pad_x - icon_w - icon_gap)
    local q_layout, _, q_h = layout_text(cr, shown_text, desc_main, query_max_w,
      placeholder and Pango.EllipsizeMode.END or Pango.EllipsizeMode.START)
    local search_h = math.max(icon_h, q_h) + 2 * search_pad_y

    local footer_text = "type to filter  ·  [↑/↓] navigate  ·  [enter] open  ·  [esc] close"
    local footer_layout, _, footer_text_h = layout_text(cr, footer_text, desc_sub,
      math.max(40, panel_w - 2 * footer_pad_x))
    local footer_h = footer_text_h + 2 * footer_pad_y

    -- Launcher and window search share the same default window size
    -- (1024x820) and stay centered on screen.
    local panel_target_h = math.min(820, H - 2 * edge_margin)
    local max_results_h = math.max(60, panel_target_h - search_h - footer_h)

    -- Measure groups, headers and rows. Reserve a gutter for the scrollbar
    -- when the content overflows so the bar never overlaps rows/badges.
    local sb_w = math.max(2, math.floor(gap / 4 + 0.5))
    local sb_gap = gap
    local row_area_w = panel_w - 2 * row_margin_x

    -- Only sample font heights are needed to lay out every row; Pango layouts
    -- are built lazily as elements actually scroll into the viewport. This
    -- avoids creating ~100 layouts before the first launcher frame paints.
    local sample_title_h = select(3, layout_text(cr, "Ag", desc_row_title))
    local sample_sub_h = select(3, layout_text(cr, "Ag", desc_row_sub))
    local sample_group_h = select(3, layout_text(cr, "Ag", desc_group))
    local sample_group_count_h = select(3, layout_text(cr, "Ag", desc_group_count))
    local header_h_sample = math.max(sample_group_h, sample_group_count_h)
    local row_with_sub_h = sample_title_h + inner_gap + sample_sub_h + 2 * row_pad_y
    local row_no_sub_h = sample_title_h + 2 * row_pad_y
    local empty_h_sample = sample_sub_h + 2 * pad

    local elements, row_elements = {}, {}
    do
      local y = results_pad_y
      local row_index = 0
      local show_headers = #groups > 1
      for _, g in ipairs(filtered) do
        if show_headers then
          local count_text = tostring(g.total) ..
            (g.total > g.limit and (" / " .. tostring(g.limit)) or "")
          elements[#elements + 1] = {
            kind = "header", y = y, h = header_h_sample,
            title_text = g.title, count_text = count_text,
          }
          y = y + header_h_sample + gap
        end
        for _, item in ipairs(g.items) do
          row_index = row_index + 1
          local has_sub = item.subtitle and item.subtitle ~= ""
          local row_h = has_sub and row_with_sub_h or row_no_sub_h
          local el = {
            kind = "row", y = y, h = row_h, item = item, index = row_index,
          }
          elements[#elements + 1] = el
          row_elements[row_index] = el
          y = y + row_h + gap
        end
      end
      if #filtered == 0 then
        elements[#elements + 1] = {
          kind = "empty", y = y, h = empty_h_sample,
          text = loading and "Loading…" or "No matches",
        }
        y = y + empty_h_sample + gap
      end
      content_h = y
    end
    if content_h > max_results_h then
      row_area_w = panel_w - 2 * row_margin_x - sb_w - sb_gap
    end

    local function prepare_header(el)
      if el.title_layout then return end
      el.title_layout = layout_text(cr, el.title_text, desc_group)
      el.count_layout, el.count_w = layout_text(cr, el.count_text, desc_group_count)
    end

    local function prepare_row(el)
      if el.title_layout then return end
      local item = el.item
      local badge_layout, badge_w, badge_h = nil, 0, 0
      local badge_box_w, badge_box_h = 0, 0
      if item.badge and item.badge ~= "" then
        badge_layout, badge_w, badge_h = layout_text(cr, item.badge, desc_badge)
        badge_box_w = badge_w + 2 * badge_pad_x
        badge_box_h = badge_h + 2 * badge_pad_y
      end
      local badge_gap = badge_box_w > 0 and gap or 0
      local text_w = row_area_w - 2 * row_pad_x - row_icon_size - row_icon_gap
      local title_max_w = math.max(20, text_w - badge_box_w - badge_gap)
      local title_layout, _, title_h = layout_text(cr, item.title or "",
        desc_row_title, title_max_w)
      local sub_layout, sub_h = nil, 0
      if item.subtitle and item.subtitle ~= "" then
        sub_layout, _, sub_h = layout_text(cr, item.subtitle, desc_row_sub,
          math.max(20, text_w - badge_box_w - badge_gap))
      end
      el.title_layout, el.title_h = title_layout, title_h
      el.sub_layout, el.sub_h = sub_layout, sub_h
      el.badge_layout, el.badge_w, el.badge_h = badge_layout, badge_w, badge_h
      el.badge_box_w, el.badge_box_h = badge_box_w, badge_box_h
    end
    local results_h = max_results_h
    local panel_h = search_h + results_h + footer_h
    local panel_x = math.floor((W - panel_w) / 2)
    local panel_y = math.floor((H - panel_h) / 2)
    local search_y = panel_y
    local results_y = panel_y + search_h
    local footer_y = results_y + results_h

    -- Keep selected row in view unless the user is mouse-wheel scrolling.
    if reveal_selection then
      local sel = row_elements[selected]
      if sel then
        if sel.y < scroll_y then
          scroll_y = sel.y
        elseif sel.y + sel.h > scroll_y + results_h then
          scroll_y = sel.y + sel.h - results_h
        end
      end
    end
    local max_scroll = math.max(0, content_h - results_h)
    if scroll_y > max_scroll then scroll_y = max_scroll end
    if scroll_y < 0 then scroll_y = 0 end
    reveal_selection = false
    scroll_state.max_scroll = max_scroll
    scroll_state.results_h = results_h
    scroll_state.row_step = row_elements[1] and (row_elements[1].h + gap) or 40

    panel_rect = { x = panel_x, y = panel_y, w = panel_w, h = panel_h }
    hit_rows = {}

    -- Panel body + border.
    cr:new_path()
    rounded_rect(cr, panel_x, panel_y, panel_w, panel_h, corner)
    set_color(cr, t.bg, 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, t.border, 1)
    cr:stroke()

    -- Search field background (rounded top only).
    cr:save()
    cr:new_path()
    top_rounded_rect(cr, panel_x, search_y, panel_w, search_h, corner)
    cr:clip()
    set_color(cr, t.surface, 1)
    cr:rectangle(panel_x, search_y, panel_w, search_h)
    cr:fill()
    cr:restore()

    -- Search row.
    local icon_x = panel_x + search_pad_x
    Icons.draw_centered(cr, "\u{e8b6}",
      icon_x + icon_w / 2, search_y + search_h / 2, desc_search_icon, t.accent, 1)
    local text_x = icon_x + icon_w + icon_gap
    local text_y = search_y + math.floor((search_h - q_h) / 2)
    cr:save()
    cr:new_path()
    cr:rectangle(text_x, search_y, math.max(1, panel_x + panel_w - search_pad_x - text_x), search_h)
    cr:clip()
    draw_text(cr, q_layout, text_x, text_y, placeholder and t.muted or t.fg, 1)
    if caret_on then
      local pos = entry:get_position()
      local prefix = cursor_byte_prefix(query, pos)
      local p_layout, p_w = layout_text(cr, prefix, desc_main)
      if p_w > query_max_w then p_w = query_max_w end
      local caret_x = math.min(text_x + p_w, panel_x + panel_w - search_pad_x - 1)
      local caret_h = math.floor(q_h * 0.78)
      local caret_y = search_y + math.floor((search_h - caret_h) / 2)
      set_color(cr, t.accent, 1)
      cr:set_line_width(math.max(1, math.floor(base_padding / 6 + 0.5)))
      cr:move_to(caret_x + 1, caret_y)
      cr:line_to(caret_x + 1, caret_y + caret_h)
      cr:stroke()
    end
    cr:restore()

    -- Search separator.
    local sep_y = search_y + search_h
    set_color(cr, t.border, 1)
    cr:set_line_width(1)
    cr:move_to(panel_x, sep_y + 0.5)
    cr:line_to(panel_x + panel_w, sep_y + 0.5)
    cr:stroke()

    -- Results (clipped, scrolled).
    cr:save()
    cr:new_path()
    cr:rectangle(panel_x, results_y, panel_w, results_h)
    cr:clip()
    for _, el in ipairs(elements) do
      local ey = results_y + el.y - scroll_y
      if el.kind == "header" then
        if ey + el.h >= results_y and ey <= results_y + results_h then
          prepare_header(el)
          local hx = panel_x + row_margin_x + row_pad_x
          local hy = ey
          draw_text(cr, el.title_layout, hx, hy, t.fg, 1)
          local cx = panel_x + row_margin_x + row_area_w - row_pad_x - el.count_w
          draw_text(cr, el.count_layout, cx, hy, t.muted, 1)
        end
      elseif el.kind == "row" then
        if ey + el.h >= results_y and ey <= results_y + results_h then
          prepare_row(el)
          local rx = panel_x + row_margin_x
          local rw = row_area_w
          if el.index == selected then
            cr:new_path()
            rounded_rect(cr, rx, ey, rw, el.h, corner)
            set_color(cr, t.surface_alt, 1)
            cr:fill_preserve()
            cr:set_line_width(1)
            set_color(cr, t.accent, 1)
            cr:stroke()
          end
          local icon_x = rx + row_pad_x
          local icon_y = ey + math.floor((el.h - row_icon_size) / 2)
          draw_item_icon(cr, el.item, icon_x, icon_y, row_icon_size,
            el.index == selected)
          local tx = rx + row_pad_x + row_icon_size + row_icon_gap
          local ty = ey + row_pad_y
          draw_text(cr, el.title_layout, tx, ty, t.fg, 1)
          if el.badge_layout then
            local bx = rx + rw - row_pad_x - el.badge_box_w
            local by = ey + math.floor((el.h - el.badge_box_h) / 2)
            cr:new_path()
            rounded_rect(cr, bx, by, el.badge_box_w, el.badge_box_h,
              math.min(corner, math.max(2, math.floor(base_padding / 3 + 0.5))))
            set_color(cr, t.bg, 1)
            cr:fill_preserve()
            cr:set_line_width(1)
            set_color(cr, t.border, 1)
            cr:stroke()
            draw_text(cr, el.badge_layout, bx + badge_pad_x, by + badge_pad_y,
              t.accent, 1)
          end
          if el.sub_layout then
            local sy = ty + el.title_h + inner_gap
            draw_text(cr, el.sub_layout, tx, sy, t.muted, 1)
          end
          hit_rows[#hit_rows + 1] = {
            x = rx, y = ey, w = rw, h = el.h, item = el.item, index = el.index,
          }
        end
      elseif el.kind == "empty" then
        if ey + el.h >= results_y and ey <= results_y + results_h then
          if not el.layout then el.layout = layout_text(cr, el.text, desc_sub) end
          local layout = el.layout
          local ew, eh = layout:get_pixel_size()
          draw_text(cr, layout,
            math.floor(panel_x + row_margin_x + (row_area_w - ew) / 2),
            math.floor(ey + (el.h - eh) / 2),
            t.muted, 1)
        end
      end
    end
    cr:restore()

    -- Scrollbar when results overflow (in its reserved gutter).
    if content_h > results_h and results_h > 0 then
      local sb_x = panel_x + panel_w - row_margin_x - sb_w
      local track_y = results_y + results_pad_y
      local track_h = math.max(10, results_h - 2 * results_pad_y)
      local thumb_h = math.max(18, math.floor(track_h * results_h / content_h))
      local max_thumb_y = track_h - thumb_h
      local thumb_y = track_y + math.floor(max_thumb_y * (max_scroll > 0 and scroll_y / max_scroll or 0))
      cr:new_path()
      rounded_rect(cr, sb_x, track_y, sb_w, track_h, sb_w / 2)
      set_color(cr, t.border, 0.35)
      cr:fill()
      cr:new_path()
      rounded_rect(cr, sb_x, thumb_y, sb_w, thumb_h, sb_w / 2)
      set_color(cr, t.accent, 0.85)
      cr:fill()
    end

    -- Footer separator + text.
    set_color(cr, t.border, 1)
    cr:set_line_width(1)
    cr:move_to(panel_x, footer_y + 0.5)
    cr:line_to(panel_x + panel_w, footer_y + 0.5)
    cr:stroke()
    draw_text(cr, footer_layout, panel_x + footer_pad_x,
      footer_y + footer_pad_y, t.muted, 1)

    return true
  end

  area.on_draw = draw

  local function handle_click(event)
    entry:grab_focus()
    local x, y = event.x, event.y
    for _, r in ipairs(hit_rows) do
      if x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h then
        finish(r.item.action)
        return true
      end
    end
    local pr = panel_rect
    if pr and (x < pr.x or x > pr.x + pr.w or y < pr.y or y > pr.y + pr.h) then
      finish(nil)
      return true
    end
    return true
  end

  local function handle_scroll(event)
    if DEBUG then
      io.stderr:write(string.format("DEBUG scroll x=%.1f y=%.1f dir=%s dy=%s max=%s\n",
        event.x or -1, event.y or -1, tostring(event.direction),
        tostring(event.delta_y), tostring(scroll_state.max_scroll)))
    end
    local pr = panel_rect
    if pr then
      local x, y = event.x, event.y
      if x < pr.x or x > pr.x + pr.w or y < pr.y or y > pr.y + pr.h then
        if DEBUG then io.stderr:write("DEBUG scroll outside panel\n") end
        return true
      end
    end
    if scroll_state.max_scroll <= 0 then return true end
    local dir = event.direction
    local ds = tostring(dir)
    local delta = 0
    if dir == 0 or ds == "UP" then
      delta = -1
    elseif dir == 1 or ds == "DOWN" then
      delta = 1
    elseif dir == 4 or ds == "SMOOTH" then
      delta = tonumber(event.delta_y) or 0
    end
    if DEBUG then
      io.stderr:write(string.format("DEBUG scroll dir=%s type=%s delta=%s\n",
        ds, type(dir), tostring(delta)))
    end
    if delta ~= 0 then
      local step = scroll_state.row_step or 40
      scroll_y = math.max(0, math.min(scroll_state.max_scroll, scroll_y + delta * step))
      reveal_selection = false
      -- Keep the selection on a visible row while scrolling so Enter and
      -- arrow keys continue from what the user can see.
      local view_bottom = scroll_y + (scroll_state.results_h or 0)
      local candidate = nil
      if delta > 0 then
        for i, el in ipairs(row_elements) do
          if el.y + el.h > scroll_y then candidate = i; break end
        end
      else
        for i = #row_elements, 1, -1 do
          local el = row_elements[i]
          if el.y < view_bottom then candidate = i; break end
        end
      end
      if candidate then selected = candidate end
      area:queue_draw()
    end
    return true
  end

  area.on_button_press_event = function(_, event) return handle_click(event) end
  area.on_scroll_event = function(_, event) return handle_scroll(event) end
  area.on_motion_notify_event = function(_, event)
    local x, y = event.x, event.y
    for _, r in ipairs(hit_rows) do
      if x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h then
        if selected ~= r.index then
          selected = r.index
          reveal_selection = false
          area:queue_draw()
        end
        break
      end
    end
    return false
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Down then move_selection(selected + 1); return true
    elseif k == Gdk.KEY_Up then move_selection(selected - 1); return true
    elseif k == Gdk.KEY_Page_Down then move_selection(selected + 6); return true
    elseif k == Gdk.KEY_Page_Up then move_selection(selected - 6); return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      if rows[selected] then finish(rows[selected].action) end
      return true
    elseif k == Gdk.KEY_Escape then
      finish(nil)
      return true
    end
    return false
  end

  local function insert_printable(event)
    local state = event.state or 0
    if state % 2 >= 1 then return false end -- no modifier bitmask guessing
    local okc, ctrl = pcall(function()
      return (state & Gdk.ModifierType.CONTROL_MASK) ~= 0
    end)
    if okc and ctrl then return false end
    local text = nil
    pcall(function() text = event.string end)
    if not text or text == "" then
      local ok_u, cp = pcall(function() return Gdk.keyval_to_unicode(event.keyval) end)
      if ok_u and cp and cp > 0 then
        local ok_c, ch = pcall(utf8.char, cp)
        if ok_c then text = ch end
      end
    end
    if not text or text == "" or text:match("[%c]") then return false end
    entry:set_text((entry:get_text() or "") .. text)
    entry:set_position(-1)
    entry:grab_focus()
    return true
  end

  entry.on_key_press_event = function(_, event) return handle_key(event) end
  win.on_key_press_event = function(_, event)
    if handle_key(event) then return true end
    if not entry.is_focus and insert_printable(event) then return true end
    return false
  end

  -- Niri buffers characters typed while the overlay is still starting up in a
  -- query file (so a fast second keystroke is never dropped). Adopt any newer
  -- buffer until the overlay has keyboard focus; once focused, Niri stops
  -- writing and the entry owns editing exclusively.
  local function sync_query_file()
    if not query_file then return end
    local text = read_query_file(query_file)
    if not text then return end
    if file_synced_text == text then return end
    local current = entry:get_text() or ""
    if file_synced_text == nil or current == file_synced_text then
      file_synced_text = text
      entry:set_text(text)
      entry:set_position(-1)
    elseif current:sub(1, #file_synced_text) == file_synced_text then
      -- A character arrived in the entry just before the final buffered
      -- character was synced: preserve it after the buffered prefix.
      local suffix = current:sub(#file_synced_text + 1)
      file_synced_text = text
      entry:set_text(text .. suffix)
      entry:set_position(-1)
    else
      file_synced_text = text
    end
  end

  local function clear_file_timer()
    if file_refresh_timer then
      pcall(GLib.source_remove, file_refresh_timer)
      file_refresh_timer = nil
    end
  end

  local function schedule_refresh()
    local raw_query = (entry:get_text() or ""):match("^%s*(.-)%s*$")
    clear_file_timer()
    if raw_query == "" then
      refresh_matches(false)
      return
    end
    -- Apps, windows and actions refresh immediately; only the file index
    -- query is debounced so rapid typing never blocks on larger lists.
    refresh_matches(true)
    file_refresh_timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 150, function()
      file_refresh_timer = nil
      if not closing then refresh_matches(false) end
      return false
    end)
  end

  entry:set_text(initial_query)
  entry:set_position(-1)
  entry.on_changed = function() schedule_refresh() end
  schedule_refresh()

  if query_file then
    entry.on_focus_in_event = function(_, event)
      sync_query_file()
      return false
    end
    win.on_focus_in_event = function(_, event)
      sync_query_file()
      return false
    end
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 15, function()
      if closing then return false end
      sync_query_file()
      return true
    end)
  end

  -- Focus the hidden entry before the layer surface maps so keystrokes that
  -- arrive right as Niri hands keyboard focus to the overlay are not lost.
  UIKit.present(surface, {
    focus = false,
    realize = false,
    exclude_top = false,
    is_closing = function() return closing end,
    before_show = function(sf)
      sf.win:set_focus(entry)
      entry:grab_focus()
    end,
    on_idle = function()
      sync_query_file()
      entry:grab_focus()
      entry:set_position(-1)
      area:queue_draw()
    end,
  })
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 530, function()
    if closing then return false end
    caret_on = not caret_on
    area:queue_draw()
    return true
  end)
  if opts.load_groups then
    GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, function()
      if closing then return false end
      local ok, loaded = pcall(opts.load_groups)
      loading = false
      if ok and type(loaded) == "table" then
        groups = loaded
      elseif not ok then
        io.stderr:write("signal-de-overview: failed to load search groups: " .. tostring(loaded) .. "\n")
      end
      schedule_refresh()
      return false
    end)
  end

  Gtk.main()
  if win then win:destroy() end
  return result_action
end

return M
