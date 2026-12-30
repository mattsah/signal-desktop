-- Reusable themed file picker overlay: directory browser with image previews,
-- keyboard/mouse navigation, and optional image-only filtering.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local UI = require("signal.ui")
local UIKit = require("signal.uikit")

local M = {}

local hex_rgb = UIKit.hex_rgb
local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text

local IMAGE_EXTS = {
  png = true, jpg = true, jpeg = true, webp = true, avif = true,
  bmp = true, gif = true, tif = true, tiff = true,
}

local function is_image(path)
  local ext = tostring(path or ""):lower():match("%.([^./]+)$")
  return ext ~= nil and IMAGE_EXTS[ext] == true
end

local function is_dir(path)
  if not path or path == "" or not U.exists(path) then return false end
  return U.run("test -d " .. U.shell_quote(path) .. " 2>/dev/null",
    { log = "/dev/null" })
end

local function normalize_start(path)
  local home = S.HOME or ""
  if not path or path == "" then path = home end
  if path:sub(1, 1) ~= "/" then
    path = (home ~= "" and home or "/") .. "/" .. path
  end
  if not is_dir(path) and U.exists(path) then
    path = path:match("^(.*)/[^/]+$") or "/"
  end
  if not is_dir(path) then
    if home ~= "" and is_dir(home) then path = home else path = "/" end
  end
  if #path > 1 then path = path:gsub("/+$", "") end
  return path
end

-- Read one directory level for the picker. Hidden entries are omitted and
-- directories sort before files. When opts.images is true only image files
-- are included alongside directories.
function M.read_directory(path, opts)
  opts = opts or {}
  local entries = {}
  if path ~= "/" then
    local parent = path:match("^(.*)/[^/]+$")
    if not parent or parent == "" then parent = "/" end
    entries[#entries + 1] = { name = "..", kind = "parent", path = parent }
  end
  local ok, _, out = U.run("find " .. U.shell_quote(path) ..
    " -mindepth 1 -maxdepth 1 -printf '%y\\t%f\\n' 2>/dev/null",
    { log = "/dev/null" })
  if ok then
    for line in (out or ""):gmatch("(.-)\n") do
      local typ, name = line:match("^([^\t])\t(.+)$")
      if name and name:sub(1, 1) ~= "." then
        if typ == "d" then
          entries[#entries + 1] = {
            name = name, kind = "dir",
            path = (path == "/" and "" or path) .. "/" .. name,
          }
        elseif typ == "f" and (not opts.images or is_image(name)) then
          entries[#entries + 1] = {
            name = name, kind = "file",
            path = (path == "/" and "" or path) .. "/" .. name,
          }
        end
      end
    end
  end
  local rank = { parent = 0, dir = 1, file = 2 }
  table.sort(entries, function(a, b)
    if rank[a.kind] ~= rank[b.kind] then return rank[a.kind] < rank[b.kind] end
    return a.name:lower() < b.name:lower()
  end)
  return entries
end

local function hash_text(text)
  local h = 2166136261
  for i = 1, #text do
    h = ((h ~ text:byte(i)) * 16777619) & 0xffffffff
  end
  return string.format("%08x", h)
end

local function thumb_cache_path(path, w, h, bg)
  local ok, _, out = U.run("stat -c '%Y:%s' " .. U.shell_quote(path) ..
    " 2>/dev/null", { log = "/dev/null" })
  local stat = ok and U.trim(out or "") or ""
  local key = tostring(path) .. ":" .. stat .. ":" .. tostring(w) .. "x" ..
    tostring(h) .. ":" .. tostring(bg)
  return S.CACHE .. "/file-picker-thumbs/" .. hash_text(key) .. "-" ..
    tostring(w) .. "x" .. tostring(h) .. ".jpg"
end

local function ensure_thumb(path, w, h, bg)
  local dest = thumb_cache_path(path, w, h, bg)
  if U.exists(dest) and (U.file_size(dest) or 0) > 0 then return dest end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil end
  local dir = dest:match("^(.*)/[^/]+$")
  if dir then U.mkdir(dir) end
  local tmp = dest .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999)) .. ".jpg"
  local cmd = U.shell_quote(tool) .. " " .. U.shell_quote(path) ..
    " -auto-orient -background " .. U.shell_quote(bg or "#000000") ..
    " -thumbnail '" .. tostring(w) .. "x" .. tostring(h) .. "^'" ..
    " -gravity center -extent " .. tostring(w) .. "x" .. tostring(h) .. " " ..
    " -alpha remove -alpha off -quality 85 " .. U.shell_quote(tmp) ..
    " 2>/dev/null"
  local ok = U.run(cmd, { log = "/dev/null" })
  if ok and U.exists(tmp) and (U.file_size(tmp) or 0) > 0 then
    if os.rename(tmp, dest) then return dest end
  end
  os.remove(tmp)
  return nil
end

function M.run(opts)
  opts = opts or {}
  local title = opts.title or "Choose file"
  local image_only = opts.images == true or opts.filter == "images"
  UIKit.init_app("signal-de-file-picker", title)
  local t = T.load()
  local surface = UIKit.create_surface({
    title = title,
    namespace = "signal-de-file-picker",
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH
  local m = UIKit.metrics(t)
  local spacing = m.spacing
  local base_padding = m.base_padding
  local padding, button_padding = m.padding, m.button_padding
  local corner, base_font = m.corner, m.base_font
  local unit = m.gap
  -- Picker text uses one display size; hierarchy comes from weight/color.
  local picker_size = base_font * 1.25
  local desc_title = make_desc(t.font, picker_size, true)
  local desc_row = make_desc(t.font, picker_size, false)
  local desc_sub = make_desc(t.font, picker_size, false)
  local icon_theme = (Gtk.IconTheme.new and Gtk.IconTheme.new()) or
    Gtk.IconTheme.get_default()
  pcall(function()
    local resolved = T.icon_theme_name(t)
    if resolved and resolved ~= "" then icon_theme:set_custom_theme(resolved) end
  end)
  local wp_bg = t.bg or "#000000"

  local closing = false
  local chosen_path = nil
  local state = {
    cwd = normalize_start(opts.start),
    entries = {},
    selected = 1,
    scroll = 0,
    last_click_index = nil,
    last_click_time = nil,
  }
  state.entries = M.read_directory(state.cwd, { images = image_only })

  local panel_rect = nil
  local hit_rows = {}
  local icon_pixbufs = {}
  local picker_thumbs = {}
  local picker_thumb_queue = {}
  local picker_thumb_worker = false
  local thumb_timer_id = nil
  local visible_thumb_keys = {}

  local function get_icon_pixbuf(name, px, fallbacks)
    local scale = math.max(1, math.floor(area:get_scale_factor() + 0.5))
    local key = name .. "@" .. px .. "@" .. scale
    if icon_pixbufs[key] ~= nil then return icon_pixbufs[key] or nil end
    local names = { name }
    for _, fb in ipairs(fallbacks or {}) do names[#names + 1] = fb end
    local pb = nil
    for _, cand in ipairs(names) do
      local ok, res = pcall(function()
        return icon_theme:load_icon(cand, math.floor(px * scale + 0.5), 0)
      end)
      if ok and res then pb = res; break end
    end
    icon_pixbufs[key] = pb or false
    return pb
  end

  local function cancel_thumb_timer()
    if thumb_timer_id then
      pcall(GLib.source_remove, thumb_timer_id)
      thumb_timer_id = nil
    end
  end

  local function schedule_picker_thumb_worker()
    if closing or picker_thumb_worker then return end
    picker_thumb_worker = true
    GLib.idle_add(GLib.PRIORITY_LOW, function()
      if closing then picker_thumb_worker = false; return false end
      local job = table.remove(picker_thumb_queue, 1)
      if not job then picker_thumb_worker = false; return false end
      if not visible_thumb_keys[job.key] then
        -- The user moved on before this thumbnail's turn; drop the stale job
        -- and let it be requested again if it scrolls back into view.
        picker_thumbs[job.key] = nil
      else
        local tp = ensure_thumb(job.path, job.w, job.h, job.bg)
        local pb = nil
        if tp then
          local ok, res = pcall(GdkPixbuf.Pixbuf.new_from_file, tp)
          if ok then pb = res end
        end
        picker_thumbs[job.key] = pb or false
        if not closing then area:queue_draw() end
      end
      if #picker_thumb_queue > 0 then return true end
      picker_thumb_worker = false
      return false
    end)
  end

  -- Wait for arrow-key navigation to pause before decoding/rendering
  -- previews, so flying through a folder does not queue stale work.
  local function schedule_thumb_debounced()
    if closing or picker_thumb_worker or thumb_timer_id then return end
    thumb_timer_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 90, function()
      thumb_timer_id = nil
      if closing then return false end
      schedule_picker_thumb_worker()
      return false
    end)
  end

  local function get_picker_thumb(path, w, h)
    local key = path .. "@" .. w .. "x" .. h
    local entry = picker_thumbs[key]
    if entry == nil then
      picker_thumbs[key] = "loading"
      picker_thumb_queue[#picker_thumb_queue + 1] = {
        key = key, path = path, w = w, h = h, bg = wp_bg,
      }
    end
    if entry == nil or entry == "loading" then
      schedule_thumb_debounced()
      return nil
    end
    if entry == false then return nil end
    return entry
  end

  local function close_picker(path)
    if closing then return end
    chosen_path = path
    closing = true
    Gtk.main_quit()
  end

  local function picker_enter(entry)
    if not entry then return end
    if entry.kind == "file" then
      close_picker(entry.path)
    else
      state.cwd = entry.path
      state.entries = M.read_directory(entry.path, { images = image_only })
      state.selected = 1
      state.scroll = 0
      state.last_click_index = nil
      state.last_click_time = nil
      cancel_thumb_timer()
      visible_thumb_keys = {}
      area:queue_draw()
    end
  end

  local function picker_move(delta)
    if #state.entries == 0 then return end
    state.selected = math.max(1, math.min(#state.entries,
      state.selected + delta))
    state.last_click_index = nil
    state.last_click_time = nil
    cancel_thumb_timer()
    area:queue_draw()
  end

  local function draw_picker(cr, W, H)
    visible_thumb_keys = {}
    local edge = padding + spacing
    local panel_w = math.min(760, W - 2 * edge)
    local panel_h = math.min(math.floor(H * 0.65), 620)
    local px = math.floor((W - panel_w) / 2)
    local py = math.floor((H - panel_h) / 2)
    panel_rect = { x = px, y = py, w = panel_w, h = panel_h }

    cr:set_source_rgba(0, 0, 0, 0.45)
    cr:rectangle(0, 0, W, H)
    cr:fill()

    cr:new_path()
    rounded_rect(cr, px, py, panel_w, panel_h, corner)
    set_color(cr, t.surface, 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, t.border, 1)
    cr:stroke()

    local title_layout, _, title_h = layout_text(cr, title, desc_title,
      panel_w - 2 * padding)
    local ty = py + padding
    draw_text(cr, title_layout, px + padding, ty, t.fg, 1)
    local path_layout, _, path_h = layout_text(cr, state.cwd, desc_sub,
      panel_w - 2 * padding)
    local py_path = ty + title_h + unit
    draw_text(cr, path_layout, px + padding, py_path, t.muted, 1)
    local header_bottom = py_path + path_h

    local footer_layout, _, footer_h = layout_text(cr,
      "[↑/↓] select  ·  [enter] open  ·  [←] parent  ·  [esc] cancel",
      desc_sub, panel_w - 2 * padding)
    local footer_y = py + panel_h - padding - footer_h
    local divider_y = footer_y - unit
    set_color(cr, t.border, 1)
    cr:set_line_width(1)
    cr:move_to(px + padding, divider_y + 0.5)
    cr:line_to(px + panel_w - padding, divider_y + 0.5)
    cr:stroke()
    draw_text(cr, footer_layout, px + padding, footer_y, t.muted, 1)

    local list_x = px + padding
    local list_y = header_bottom + unit
    local list_bottom = divider_y - unit
    local sb_w = math.max(2, math.floor(spacing / 4 + 0.5))
    local sb_gap = unit
    local content_w = panel_w - 2 * padding - sb_w - sb_gap
    local visible_h = math.max(10, list_bottom - list_y)

    local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_row)
    local scale = math.max(1, math.floor(area:get_scale_factor() + 0.5))
    local box_w = math.max(40, math.floor(base_padding * 4 + 6))
    local box_h = box_w
    local icon_size = box_h
    local row_vpad = button_padding
    local row_gap = unit
    local row_h = math.max(sample_h + 2 * button_padding, box_h + 2 * row_vpad)
    local row_step = row_h + row_gap
    local entries = state.entries
    local total_h = #entries > 0 and (#entries * row_step - row_gap) or 0
    local max_scroll = math.max(0, total_h - visible_h)
    local sel_top = (state.selected - 1) * row_step
    local sel_bottom = sel_top + row_h
    if sel_top < state.scroll then
      state.scroll = sel_top
    elseif sel_bottom > state.scroll + visible_h then
      state.scroll = sel_bottom - visible_h
    end
    state.scroll = math.max(0, math.min(max_scroll, state.scroll))

    hit_rows = {}
    cr:save()
    cr:new_path()
    cr:rectangle(list_x, list_y, content_w, visible_h)
    cr:clip()
    if #entries == 0 then
      local empty_text = image_only and "No images in this folder"
        or "No files in this folder"
      local empty_layout, ew, eh = layout_text(cr, empty_text, desc_row)
      draw_text(cr, empty_layout,
        math.floor(list_x + (content_w - ew) / 2),
        math.floor(list_y + (visible_h - eh) / 2), t.muted, 1)
    else
      for i, entry in ipairs(entries) do
        local y = list_y + (i - 1) * row_step - state.scroll
        if y + row_h >= list_y and y <= list_y + visible_h then
          local row_pad_x = button_padding
          if i == state.selected then
            cr:new_path()
            rounded_rect(cr, list_x, y, content_w, row_h, corner)
            set_color(cr, t.surface_alt, 1)
            cr:fill_preserve()
            cr:set_line_width(1)
            set_color(cr, t.accent, 1)
            cr:stroke()
          end
          local box_x = list_x + row_pad_x
          local box_y = y + math.floor((row_h - box_h) / 2)
          local image_file = entry.kind == "file" and is_image(entry.path)
          local thumb_pb = nil
          if image_file then
            local tw, th = box_w * scale, box_h * scale
            visible_thumb_keys[entry.path .. "@" .. tw .. "x" .. th] = true
            thumb_pb = get_picker_thumb(entry.path, tw, th)
          end
          if thumb_pb then
            local iw, ih = thumb_pb:get_width(), thumb_pb:get_height()
            cr:save()
            cr:new_path()
            rounded_rect(cr, box_x, box_y, box_w, box_h,
              math.max(2, math.floor(corner * 0.6 + 0.5)))
            cr:clip()
            cr:translate(box_x, box_y)
            cr:scale(box_w / iw, box_h / ih)
            Gdk.cairo_set_source_pixbuf(cr, thumb_pb, 0, 0)
            cr:paint()
            cr:restore()
          elseif entry.kind == "file" then
            local icon_pb
            if image_file then
              icon_pb = get_icon_pixbuf("image-x-generic", icon_size,
                { "image-x-generic-symbolic", "image-missing" })
            else
              icon_pb = get_icon_pixbuf("text-x-generic", icon_size,
                { "text-x-generic-symbolic", "application-octet-stream" })
            end
            if icon_pb then
              local iw, ih = icon_pb:get_width(), icon_pb:get_height()
              local isz = icon_size
              cr:save()
              cr:translate(box_x + math.floor((box_w - isz) / 2),
                box_y + math.floor((box_h - isz) / 2))
              cr:scale(isz / iw, isz / ih)
              Gdk.cairo_set_source_pixbuf(cr, icon_pb, 0, 0)
              cr:paint()
              cr:restore()
            end
          else
            local isz = icon_size
            local icon_name = entry.kind == "parent" and "folder-open" or "folder"
            local fallbacks = entry.kind == "parent"
              and { "folder-visiting", "folder-open-symbolic", "folder" }
              or { "folder-symbolic" }
            local icon_pb = get_icon_pixbuf(icon_name, isz, fallbacks)
            if icon_pb then
              local iw, ih = icon_pb:get_width(), icon_pb:get_height()
              cr:save()
              cr:translate(box_x + math.floor((box_w - isz) / 2),
                box_y + math.floor((box_h - isz) / 2))
              cr:scale(isz / iw, isz / ih)
              Gdk.cairo_set_source_pixbuf(cr, icon_pb, 0, 0)
              cr:paint()
              cr:restore()
            end
          end
          local text_x = box_x + box_w + unit
          local text_y = y + math.floor((row_h - sample_h) / 2)
          local name_layout = layout_text(cr, entry.name, desc_row,
            math.max(20, content_w - row_pad_x * 2 - box_w - unit))
          draw_text(cr, name_layout, text_x, text_y, t.fg, 1)
          hit_rows[#hit_rows + 1] = {
            y = y, h = row_h, index = i,
          }
        end
      end
    end
    cr:restore()

    if total_h > visible_h then
      local sb_x = px + panel_w - padding - sb_w
      local thumb_h = math.max(18, math.floor(visible_h * visible_h / total_h))
      local thumb_y = list_y + math.floor((visible_h - thumb_h) *
        (max_scroll > 0 and state.scroll / max_scroll or 0))
      cr:new_path()
      rounded_rect(cr, sb_x, list_y, sb_w, visible_h, sb_w / 2)
      set_color(cr, t.border, 0.35)
      cr:fill()
      cr:new_path()
      rounded_rect(cr, sb_x, thumb_y, sb_w, thumb_h, sb_w / 2)
      set_color(cr, t.accent, 0.85)
      cr:fill()
    end
  end

  area.on_draw = function(_, cr)
    local alloc = area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)
    draw_picker(cr, W, H)
    return true
  end

  local function handle_click(x, y)
    local pr = panel_rect
    if pr and x >= pr.x and x <= pr.x + pr.w and y >= pr.y and y <= pr.y + pr.h then
      for _, r in ipairs(hit_rows) do
        if y >= r.y and y <= r.y + r.h then
          local now = GLib.get_monotonic_time() / 1000
          local double = state.last_click_index == r.index
            and state.last_click_time
            and (now - state.last_click_time) <= 450
          state.selected = r.index
          if double then
            state.last_click_index = nil
            state.last_click_time = nil
            area:queue_draw()
            picker_enter(state.entries[r.index])
          else
            state.last_click_index = r.index
            state.last_click_time = now
            area:queue_draw()
          end
          return true
        end
      end
    else
      close_picker(nil)
    end
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      close_picker(nil)
      return true
    elseif k == Gdk.KEY_Up then
      picker_move(-1)
      return true
    elseif k == Gdk.KEY_Down then
      picker_move(1)
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter or k == Gdk.KEY_Right then
      picker_enter(state.entries[state.selected])
      return true
    elseif k == Gdk.KEY_Left or k == Gdk.KEY_BackSpace then
      for _, entry in ipairs(state.entries) do
        if entry.kind == "parent" then picker_enter(entry); break end
      end
      return true
    end
    return false
  end

  area.on_button_press_event = function(_, event)
    area:grab_focus()
    return handle_click(event.x, event.y)
  end
  area.on_scroll_event = function(_, event)
    local ds = tostring(event.direction)
    local delta = 0
    if event.direction == 0 or ds == "UP" then delta = -1
    elseif event.direction == 1 or ds == "DOWN" then delta = 1
    elseif event.direction == 4 or ds == "SMOOTH" then delta = (tonumber(event.delta_y) or 0) end
    if delta > 0 then picker_move(1)
    elseif delta < 0 then picker_move(-1) end
    return true
  end
  win.on_key_press_event = function(_, event) return handle_key(event) end
  UI.on_close(function() close_picker(nil) end)

  local ready_announced = false
  local function announce_ready()
    if ready_announced then return end
    ready_announced = true
    if not opts.ready_file or opts.ready_file == "" then return end
    local parent = opts.ready_file:match("^(.*)/[^/]+$")
    if parent then U.mkdir(parent) end
    local tmp = opts.ready_file .. ".tmp." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000, 999999))
    if U.write(tmp, "1\n") then os.rename(tmp, opts.ready_file) end
  end

  UIKit.present(surface, {
    realize = false,
    exclude_top = false,
    is_closing = function() return closing end,
    on_idle = function()
      area:grab_focus()
      area:queue_draw()
      announce_ready()
    end,
  })

  Gtk.main()
  cancel_thumb_timer()
  if win then
    win:hide()
    win:destroy()
    win = nil
  end
  pcall(function()
    local display = Gdk.Display.get_default()
    if display then
      if display.flush then display:flush() end
      if display.sync then display:sync() end
    end
  end)
  return chosen_path
end

return M
