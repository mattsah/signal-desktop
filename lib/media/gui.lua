-- Floating media/audio dropdown opened from the Waybar volume module.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local GLib = lgi.require("GLib", "2.0")
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local A = require("signal.audio")
local Apps = require("signal.apps")
local Firefox = require("signal.firefox")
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

function M.run(opts)
  opts = opts or {}
  UIKit.init_app("signal-de-media", "Media")

  local t = T.load()
  local surface = UIKit.create_surface({
    title = "Media",
    namespace = "signal-de-media",
    events = { "BUTTON_PRESS", "BUTTON_RELEASE", "POINTER_MOTION", "SCROLL",
      "SMOOTH_SCROLL", "KEY_PRESS" },
  })
  local win, area = surface.win, surface.area
  local SW, SH = surface.SW, surface.SH

  local m = UIKit.metrics(t)
  local base_padding = m.base_padding
  local padding, button_padding = m.padding, m.button_padding
  local corner, base_font = m.corner, m.base_font
  local gap, tight, bar_h = m.gap, m.tight, m.bar_h

  -- All text uses the interface font size; hierarchy comes from weight/color.
  local desc_title = make_desc(t.font, base_font, true)
  local desc_label = make_desc(t.font, base_font, true)
  local desc_text = make_desc(t.font, base_font, false)
  local desc_sub = make_desc(t.font, base_font, false)
  local desc_app = make_desc(t.font, base_font, false)
  local desc_icon = Icons.desc(math.floor(base_font * 96 / 72 * 1.35 + 0.5))
  local desc_icon_small = Icons.desc(math.floor(base_font * 96 / 72 * 1.1 + 0.5))
  local desc_icon_big = Icons.desc(math.floor(base_font * 96 / 72 * 2.1 + 0.5))
  local desc_art_placeholder = Icons.desc(math.floor(base_font * 96 / 72 * 3.6 + 0.5))

  local panel_w = UIKit.dropdown_width(m, SW)
  local panel_x, panel_top = UIKit.dropdown_geometry(m, SW, SH, panel_w)

  local state = {
    loading = opts.prefetch == nil,
    volume = 0,
    muted = false,
    outputs = {},
    media = {
      available = false, status = "Stopped", title = "", artist = "",
      album = "", player = "", player_id = "", art_url = "",
    },
    dragging = false,
    pointer = { x = -1, y = -1 },
    hits = {},
    panel = nil,
    pending_volume = nil,
    vol_timer = nil,
    integration = nil,
    integration_checked = false,
  }
  local art_cache = { path = nil, pb = nil }

  local function art_path_from_url(url)
    if not url or url == "" then return nil end
    if url:sub(1, 7) == "file://" then
      local path = url:sub(8):gsub("%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
      end)
      if U.exists(path) then return path end
      return nil
    end
    if url:sub(1, 1) == "/" and U.exists(url) then return url end
    return nil
  end

  local function load_art(url)
    local path = art_path_from_url(url)
    if not path then return nil end
    if art_cache.path == path and art_cache.pb then return art_cache.pb end
    local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file, path)
    if ok and pb then
      art_cache.path = path
      art_cache.pb = pb
      return pb
    end
    return nil
  end

  local function apply_audio_snapshot(snap)
    if not state.dragging then
      state.volume = snap.volume
      state.muted = snap.muted
    end
    state.outputs = snap.outputs
  end

  local function refresh_audio()
    apply_audio_snapshot(A.snapshot(false))
  end

  local function refresh_media()
    state.media = A.media()
  end

  local function refresh_integration()
    local browser_id = Apps.get("browser")
    local check = browser_id and Firefox.integration_check(browser_id) or nil
    if not check or not check.needed then
      state.integration = nil
      return check
    end
    local entry = Apps.find(browser_id)
    check.browser_name = (entry and entry.name and entry.name ~= "" and entry.name)
      or check.browser_name or "Firefox"
    check.label = "Install " .. check.browser_name .. " integration"
    state.integration = check
    return check
  end

  local function refresh_integration_once()
    if state.integration_checked then return end
    state.integration_checked = true
    refresh_integration()
  end

  local function refresh_all(prefetched)
    local snap = prefetched or A.snapshot(true)
    apply_audio_snapshot(snap)
    if snap.media then state.media = snap.media end
  end

  local function queue_volume(v)
    v = math.max(0, math.min(1, v))
    state.volume = v
    state.muted = false
    state.pending_volume = v
    if not state.vol_timer then
      state.vol_timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 60, function()
        state.vol_timer = nil
        local pending = state.pending_volume
        state.pending_volume = nil
        if pending then A.set_volume(pending) end
        return false
      end)
    end
  end

  local function flush_volume()
    if state.vol_timer then
      GLib.source_remove(state.vol_timer)
      state.vol_timer = nil
    end
    local pending = state.pending_volume
    state.pending_volume = nil
    if pending then A.set_volume(pending) end
  end

  if opts.prefetch then
    refresh_all(A.snapshot_finish(opts.prefetch))
    state.loading = false
    opts.prefetch = nil
  end

  local closing = false
  local function finish()
    if closing then return end
    closing = true
    flush_volume()
    Gtk.main_quit()
  end
  UI.on_close(finish)

  local function build_layout(cr)
    local L = { hits = {} }
    local inner_w = panel_w - 2 * padding
    local y = panel_top + padding
    L.x = panel_x
    L.y = panel_top
    L.w = panel_w

    -- Volume section (top).
    local vol_layout, _, vol_h = layout_text(cr, "Volume", desc_label, inner_w)
    L.volume = { layout = vol_layout, x = panel_x + padding, y = y, h = vol_h }
    y = y + vol_h + gap

    -- Volume row: mute is a circular icon button with two Spacings of padding.
    local mute_glyph_l, _, mute_glyph_h = layout_text(cr, "\u{e050}", desc_icon)
    local vol_row_h = math.max(gap * 2, math.floor(mute_glyph_h + gap * 2))
    local mute_rect = {
      x = panel_x + padding, y = y, w = vol_row_h, h = vol_row_h,
      kind = "mute",
    }
    L.hits[#L.hits + 1] = mute_rect
    L.mute = mute_rect

    local pct_text = state.loading and "…"
      or string.format("%d%%", math.floor(state.volume * 100 + 0.5))
    local pct_layout, pct_w, pct_h = layout_text(cr, pct_text, desc_text)
    local pct_w_fixed = math.max(44, pct_w)
    local pct_gap = gap
    local slider_x = mute_rect.x + vol_row_h + gap
    local slider_w = panel_x + panel_w - padding - pct_w_fixed - pct_gap - slider_x
    local slider_h = math.max(6, math.floor(base_padding * 0.5 + 0.5))
    local slider_y = y + math.floor((vol_row_h - slider_h) / 2)
    L.slider = {
      x = slider_x, y = y, w = math.max(20, slider_w), h = vol_row_h,
      track_y = slider_y, track_h = slider_h,
      kind = "slider",
    }
    L.hits[#L.hits + 1] = L.slider
    L.pct = {
      layout = pct_layout,
      x = panel_x + panel_w - padding - pct_w_fixed,
      y = y + math.floor((vol_row_h - pct_h) / 2),
      w = pct_w_fixed,
    }
    y = y + vol_row_h

    -- Divider below Volume.
    y = y + gap
    L.vol_divider_y = y
    y = y + gap

    -- Media section: only present when there is a track to show or the
    -- preferred Firefox-family browser still needs its integration installed.
    local media = state.media
    local integration = state.integration
    local show_integration = not media.available and integration
      and integration.needed and integration.label
    local media_pad = gap
    local media_space = gap + media_pad
    if media.available or show_integration then
      local now_layout, _, now_h = layout_text(cr, "Now Playing", desc_label, inner_w)
      L.now = { layout = now_layout, x = panel_x + padding, y = y, h = now_h }
      y = y + now_h + media_space
    end

    if media.available then
      local thumb_pb = load_art(media.art_url)
      local thumb_size = math.max(56, math.floor(base_font * 96 / 72 * 9 + 0.5))
      local row_x = panel_x + padding
      local row_w = inner_w
      -- Keep an artwork slot even without cover art; the draw pass fills it
      -- with a placeholder music icon.
      local text_x = row_x + thumb_size + media_space
      local text_w = math.max(40, row_w - thumb_size - media_space)

      local lines = {}
      local function add_line(kind, text, desc, color, alpha, gap_before)
        local layout, w, h = layout_text(cr, text, desc, text_w)
        lines[#lines + 1] = {
          kind = kind, layout = layout, w = w, h = h, color = color,
          alpha = alpha or 1, gap_before = gap_before or tight,
        }
      end
      local title = media.title ~= "" and media.title or "Unknown title"
      local title_layout, title_w, title_h = layout_text(cr, title, desc_title, text_w)
      lines[#lines + 1] = {
        kind = "title", layout = title_layout, w = title_w, h = title_h,
        color = t.fg, alpha = 1, gap_before = 0,
      }
      local has_artist = media.artist and media.artist ~= ""
      if has_artist then
        add_line("artist", media.artist, desc_text, t.fg, 0.82)
      end
      local has_album = media.album and media.album ~= "" and media.album ~= media.title
      if has_album then
        add_line("album", media.album, desc_sub, t.muted, 1)
      end
      if not has_artist and not has_album then
        add_line("status", media.status, desc_sub, t.muted, 1)
      end
      if media.player and media.player ~= "" then
        -- Keep the source application quiet and set it apart from the track
        -- metadata with a full Spacing step.
        add_line("app", "via " .. media.player, desc_app, t.muted, 0.58, gap)
      end

      local text_block_h = 0
      for i, line in ipairs(lines) do
        if i > 1 then text_block_h = text_block_h + line.gap_before end
        text_block_h = text_block_h + line.h
      end

      -- Full-width now-playing row: artwork at the left edge, metadata filling
      -- the remaining width to the right edge.
      local art_x = row_x
      local lines_x = text_x
      L.art = { x = art_x, y = y, w = thumb_size, h = thumb_size, pb = thumb_pb }

      local text_y = y
      if text_block_h < thumb_size then
        text_y = y + math.floor((thumb_size - text_block_h) / 2)
      end
      y = y + math.max(thumb_size, text_block_h) + media_space
      local line_y = text_y
      for i, line in ipairs(lines) do
        if i > 1 then line_y = line_y + line.gap_before end
        line.x = lines_x
        line.y = line_y
        line_y = line_y + line.h
      end
      L.media_lines = lines

      -- Round icon buttons get two Spacings of padding around the icon (one
      -- Spacing on each side), keeping the icons compact inside their circles.
      local icon_size = math.max(12, math.floor(base_font * 96 / 72 * 1.3 + 0.5))
      local btn_size = math.max(gap * 2, icon_size + gap * 2)
      local actions = {
        { id = "previous", glyph = "\u{e045}" },
        { id = "play-pause", glyph = media.status == "Playing" and "\u{e034}" or "\u{e037}" },
        { id = "next", glyph = "\u{e044}" },
        { id = "stop", glyph = "\u{e047}" },
      }
      -- Center the action buttons with standard Spacing between them.
      local count = #actions
      local btn_gap = gap
      local total_w = count * btn_size + (count - 1) * btn_gap
      local controls_x = panel_x + math.floor((panel_w - total_w) / 2)
      local bx = controls_x
      local by = y
      for _, act in ipairs(actions) do
        local rect = { x = math.floor(bx + 0.5), y = by, w = btn_size, h = btn_size }
        rect.kind = "action"
        rect.action = act.id
        rect.glyph = act.glyph
        L.hits[#L.hits + 1] = rect
        bx = bx + btn_size + btn_gap
      end
      L.controls = { x = controls_x, y = by, w = total_w, h = btn_size, size = btn_size }
      y = y + btn_size + media_pad
    elseif show_integration then
      local btn_layout, btn_w, btn_h =
        layout_text(cr, integration.label, desc_label, math.max(20, inner_w - 2 * button_padding))
      local btn_box_h = btn_h + 2 * button_padding
      local rect = {
        x = panel_x + padding, y = y, w = inner_w, h = btn_box_h,
        kind = "integration", layout = btn_layout, text_w = btn_w, text_h = btn_h,
        browser_name = integration.browser_name,
      }
      L.hits[#L.hits + 1] = rect
      L.integration = rect
      y = y + btn_box_h + media_pad
    end

    if L.now then
      -- Divider below Now Playing / above Output with Spacing on both sides.
      y = y + gap
      L.divider_y = y
      y = y + gap
    end

    -- Output section (styled like Wi-Fi selections: icon, name/subtitle, check).
    local out_layout, _, out_h = layout_text(cr, "Output", desc_label, inner_w)
    L.output = { layout = out_layout, x = panel_x + padding, y = y, h = out_h }
    y = y + out_h + gap

    if state.loading then
      local loading_layout, _, loading_h = layout_text(cr,
        "Loading audio devices…", desc_sub, inner_w)
      L.output_loading = {
        layout = loading_layout, x = panel_x + padding, y = y, h = loading_h,
      }
      y = y + loading_h
    else
      local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_text)
      local sub_sample, _, sub_h = layout_text(cr, "Ag", desc_sub)
      local sink_row_h = sample_h + tight + sub_h + 2 * button_padding
      for i, out in ipairs(state.outputs) do
        local rect = {
          x = panel_x + padding, y = y, w = inner_w, h = sink_row_h,
          kind = "output", item = out, name = out.name, default = out.default,
        }
        L.hits[#L.hits + 1] = rect
        L.sinks = L.sinks or {}
        L.sinks[#L.sinks + 1] = rect
        y = y + sink_row_h
        if i < #state.outputs then y = y + gap end
      end
    end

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

    -- Panel background.
    UIKit.draw_panel(cr, L.x, L.y, L.w, L.h, corner, t)

    -- Media.
    if L.now then
      draw_text(cr, L.now.layout, L.now.x, L.now.y, t.fg, 1)
    end
    if L.art then
      local r, pb = L.art, L.art.pb
      local art_radius = math.max(2, corner / 2)
      if pb then
        local pw, ph = pb:get_width(), pb:get_height()
        if pw > 0 and ph > 0 then
          local scale = math.max(r.w / pw, r.h / ph)
          local dw, dh = pw * scale, ph * scale
          cr:save()
          cr:new_path()
          rounded_rect(cr, r.x, r.y, r.w, r.h, art_radius)
          cr:clip()
          cr:translate(r.x + (r.w - dw) / 2, r.y + (r.h - dh) / 2)
          cr:scale(scale, scale)
          Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
          cr:paint()
          cr:restore()
          cr:new_path()
          rounded_rect(cr, r.x, r.y, r.w, r.h, art_radius)
          cr:set_line_width(1)
          set_color(cr, t.border, 1)
          cr:stroke()
        end
      else
        cr:new_path()
        rounded_rect(cr, r.x, r.y, r.w, r.h, art_radius)
        set_color(cr, t.surface_alt, 1)
        cr:fill_preserve()
        cr:set_line_width(1)
        set_color(cr, t.border, 1)
        cr:stroke()
        Icons.draw_centered(cr, "\u{e405}",
          r.x + r.w / 2, r.y + r.h / 2, desc_art_placeholder, t.muted, 0.85)
      end
    end
    if L.media_lines then
      for _, line in ipairs(L.media_lines) do
        draw_text(cr, line.layout, line.x, line.y, line.color, line.alpha)
      end
    end
    if L.integration then
      local b = L.integration
      local hover = point_in(b, state.pointer.x, state.pointer.y)
      cr:new_path()
      rounded_rect(cr, b.x, b.y, b.w, b.h, math.max(2, corner / 2))
      set_color(cr, hover and t.accent or t.surface_alt, 1)
      cr:fill_preserve()
      cr:set_line_width(1)
      set_color(cr, hover and t.accent or t.border, 1)
      cr:stroke()
      local tx = b.x + math.floor((b.w - b.text_w) / 2)
      local ty = b.y + math.floor((b.h - b.text_h) / 2)
      draw_text(cr, b.layout, tx, ty, hover and t.accent_fg or t.fg, 1)
    end
    for _, hit in ipairs(L.hits) do
      if hit.kind == "action" then
        local hover = point_in(hit, state.pointer.x, state.pointer.y)
        cr:new_path()
        cr:arc(hit.x + hit.w / 2, hit.y + hit.h / 2, hit.w / 2, 0, 2 * math.pi)
        set_color(cr, hover and t.accent or t.surface_alt, 1)
        cr:fill_preserve()
        cr:set_line_width(1)
        set_color(cr, hover and t.accent or t.border, 1)
        cr:stroke()
        Icons.draw_centered(cr, hit.glyph,
          hit.x + hit.w / 2, hit.y + hit.h / 2, desc_icon_big,
          hover and t.accent_fg or t.fg, 1)
      end
    end

    -- Divider.
    if L.divider_y then
      UIKit.draw_divider(cr, L.x + padding, L.x + L.w - padding, L.divider_y, t)
    end

    -- Output devices (styled like network selection rows).
    draw_text(cr, L.output.layout, L.output.x, L.output.y, t.fg, 1)
    if L.output_loading then
      draw_text(cr, L.output_loading.layout, L.output_loading.x,
        L.output_loading.y, t.muted, 1)
    end
    if L.sinks then
      local sample_layout, _, sample_h = layout_text(cr, "Ag", desc_text)
      local sub_sample, _, sub_h = layout_text(cr, "Ag", desc_sub)
      local icon_col_w = math.max(sample_h, button_padding)
      for _, sink in ipairs(L.sinks) do
        local hover = point_in(sink, state.pointer.x, state.pointer.y)
        local check_layout, cw, ch = nil, 0, 0
        local right_w = 0
        if sink.default then
          check_layout, cw, ch = layout_text(cr, "\u{e5ca}", desc_icon_small)
          right_w = cw + gap
        end
        local text_x = sink.x + button_padding + icon_col_w + gap
        local text_w = math.max(20, sink.w - button_padding - icon_col_w - gap - gap - right_w)
        local sub_text
        if sink.kind == "card" then
          sub_text = (sink.description and sink.description ~= "") and sink.description
            or "Available output"
        elseif sink.default then
          sub_text = "Current output"
        else
          sub_text = "Available output"
        end
        UIKit.draw_option_entry(cr, {
          row = sink, tight = tight, corner = corner,
          highlight = sink.default or hover,
          pad_x = button_padding, leading_width = icon_col_w, gap = gap,
          text_x = text_x, text_w = text_w,
          title = sink.name, subtitle = sub_text,
          title_desc = desc_title, sub_desc = desc_sub,
          sub_sample_h = sub_h,
          title_color = t.fg,
          subtitle_color = sink.default and t.accent or t.muted,
          leading = function(_, r, lw, alpha)
            Icons.draw_centered(cr, "\u{e32d}",
              r.x + button_padding + lw / 2, r.y + r.h / 2,
              desc_icon, sink.default and t.accent or t.muted, alpha)
          end,
          trailing = function(_, _, alpha)
            if check_layout then
              Icons.draw_centered(cr, "\u{e5ca}",
                sink.x + sink.w - button_padding - cw / 2, sink.y + sink.h / 2,
                desc_icon_small, t.accent, alpha)
            end
          end,
        }, t)
      end
    end

    -- Volume divider + label.
    UIKit.draw_divider(cr, L.x + padding, L.x + L.w - padding, L.vol_divider_y, t)
    draw_text(cr, L.volume.layout, L.volume.x, L.volume.y, t.fg, 1)

    -- Volume row.
    local mute = L.mute
    local mute_hover = point_in(mute, state.pointer.x, state.pointer.y)
    cr:new_path()
    cr:arc(mute.x + mute.w / 2, mute.y + mute.h / 2, mute.w / 2, 0, 2 * math.pi)
    set_color(cr, mute_hover and t.accent or t.surface_alt, 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, mute_hover and t.accent or t.border, 1)
    cr:stroke()
    local mute_glyph = state.muted and "\u{e04f}" or "\u{e050}"
    Icons.draw_centered(cr, mute_glyph,
      mute.x + mute.w / 2, mute.y + mute.h / 2, desc_icon,
      mute_hover and t.accent_fg or (state.muted and t.muted or t.fg), 1)

    local slider = L.slider
    local tx, tw, th = slider.x, slider.w, slider.track_h
    local ty = slider.track_y
    cr:new_path()
    rounded_rect(cr, tx, ty, tw, th, math.floor(th / 2 + 0.5))
    set_color(cr, t.surface_alt, 1)
    cr:fill_preserve()
    cr:set_line_width(1)
    set_color(cr, t.border, 1)
    cr:stroke()
    if not state.loading then
      local fill_w = math.max(0, tw * state.volume)
      if fill_w > 0.5 then
        cr:new_path()
        rounded_rect(cr, tx, ty, fill_w, th, math.floor(th / 2 + 0.5))
        set_color(cr, state.muted and t.muted or t.accent, 1)
        cr:fill()
      end
      local thumb_x = tx + tw * state.volume
      local thumb_r = math.max(5, math.floor(th * 0.9 + 0.5))
      cr:new_path()
      cr:arc(math.max(tx, math.min(tx + tw, thumb_x)), ty + th / 2, thumb_r, 0, 2 * math.pi)
      set_color(cr, t.accent, 1)
      cr:fill_preserve()
      cr:set_line_width(1)
      set_color(cr, t.surface, 1)
      cr:stroke()
    end
    draw_text(cr, L.pct.layout, L.pct.x, L.pct.y,
      (state.loading or state.muted) and t.muted or t.fg, 1)

    return true
  end

  area.on_draw = draw

  local function hit_under(x, y)
    for _, h in ipairs(state.hits) do
      if point_in(h, x, y) then return h end
    end
    return nil
  end

  local function set_volume_from_x(x)
    local slider = nil
    for _, h in ipairs(state.hits) do
      if h.kind == "slider" then slider = h; break end
    end
    if not slider then return end
    local v = (x - slider.x) / slider.w
    queue_volume(v)
  end

  local function handle_click(x, y)
    if not point_in(state.panel, x, y) then
      finish()
      return true
    end
    if state.loading then return true end
    local hit = hit_under(x, y)
    if not hit then return true end
    if hit.kind == "action" then
      A.media_action(hit.action, state.media.player_id)
      refresh_media()
      area:queue_draw()
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 180, function()
        if closing then return false end
        refresh_media()
        area:queue_draw()
        return false
      end)
    elseif hit.kind == "integration" then
      local logs = {}
      local ok, result = pcall(Firefox.sync, false, function(line)
        logs[#logs + 1] = line
      end)
      if ok then
        pcall(function()
          require("signal.install_choices").set_browser_integration(true)
        end)
      else
        io.stderr:write("signal-de-media: integration install failed: " ..
          tostring(result) .. "\n")
      end
      refresh_integration()
      area:queue_draw()
    elseif hit.kind == "output" then
      local ok, err = A.select_output(hit.item)
      if not ok then
        io.stderr:write("signal-de-media: output switch failed: " .. tostring(err) .. "\n")
      end
      refresh_audio()
      area:queue_draw()
    elseif hit.kind == "mute" then
      flush_volume()
      A.toggle_mute()
      refresh_audio()
      area:queue_draw()
    elseif hit.kind == "slider" then
      state.dragging = true
      set_volume_from_x(x)
    end
    return true
  end

  area.on_button_press_event = function(_, event)
    area:grab_focus()
    state.pointer.x, state.pointer.y = event.x, event.y
    return handle_click(event.x, event.y)
  end

  area.on_button_release_event = function(_, event)
    state.pointer.x, state.pointer.y = event.x, event.y
    if state.dragging then
      state.dragging = false
      flush_volume()
      refresh_audio()
      area:queue_draw()
    end
    return true
  end

  area.on_motion_notify_event = function(_, event)
    state.pointer.x, state.pointer.y = event.x, event.y
    if state.dragging then set_volume_from_x(event.x) end
    area:queue_draw()
    return true
  end

  area.on_scroll_event = function(_, event)
    if state.loading then return true end
    local x, y = event.x, event.y
    if state.panel and not point_in(state.panel, x, y) then return true end
    local ds = tostring(event.direction)
    local delta = 0
    if event.direction == 0 or ds == "UP" then delta = 1
    elseif event.direction == 1 or ds == "DOWN" then delta = -1
    elseif event.direction == 4 or ds == "SMOOTH" then
      local dy = tonumber(event.delta_y) or 0
      if dy < 0 then delta = 1 elseif dy > 0 then delta = -1 end
    end
    if delta ~= 0 then
      queue_volume(state.volume + delta * 0.05)
      area:queue_draw()
    end
    return true
  end

  area.on_key_press_event = function(_, event)
    local k = event.keyval
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      finish()
      return true
    end
    return false
  end

  UIKit.present(surface, {
    exclude_top = true,
    bar_h = bar_h,
    is_closing = function() return closing end,
  })

  -- Fall back to querying PipeWire/MPRIS after paint if no prefetch was
  -- supplied; then check browser integration once media is known absent.
  UIKit.after_present(function()
    if closing then return end
    if state.loading then
      refresh_all()
      state.loading = false
    end
    area:queue_draw()
    if not state.media.available then
      UIKit.after_present(function()
        if closing then return end
        if not state.loading and not state.media.available then
          refresh_integration_once()
          area:queue_draw()
        end
      end)
    end
  end)

  GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
    if closing then return false end
    area:grab_focus()
    area:queue_draw()
    return false
  end)
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, function()
    if closing then return false end
    if state.loading then return true end
    refresh_all()
    if not state.media.available then refresh_integration_once() end
    area:queue_draw()
    return true
  end)

  Gtk.main()
  if win then win:destroy() end
end

return M
