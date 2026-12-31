-- Floating wallpaper selector: a transparent layer-shell deck of wallpaper
-- thumbnails. Arrow keys rotate the stack, Enter/click applies, + adds a file.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")

local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local WP = require("signal.wallpapers")
local UI = require("signal.ui")
local UIKit = require("signal.uikit")
local Fade = require("signal.fade")

local M = {}

local hex_rgb = UIKit.hex_rgb
local set_color = UIKit.set_color
local rounded_rect = UIKit.rounded_rect
local make_desc = UIKit.make_desc
local layout_text = UIKit.layout_text
local draw_text = UIKit.draw_text

local function build_slots(n, selected)
  if n == 2 then
    -- Two wallpapers are shown side by side without a carousel rotation.
    return { -0.62, 0.62 }
  end
  -- Linear order: cards do not wrap around at the ends.
  local slots = {}
  for i = 1, n do slots[i] = i - selected end
  return slots
end

local function notify(msg)
  local bin = U.which("notify-send")
  if bin then
    os.execute(U.shell_quote(bin) .. " 'Wallpapers' " .. U.shell_quote(msg) .. " >/dev/null 2>&1 &")
  end
end

function M.run(opts)
  opts = opts or {}
  local select_only = opts.select_only == true
  UIKit.init_app("signal-de-wallpapers", "Wallpapers")

  local t = T.load()
  -- Backdrop surface (blurred desktop + 75% scrim) in its own layer surface
  -- below the cards, without keep-above-fade: the compositor's theme fade
  -- covers it together with windows/Waybar, so the whole backdrop fades on
  -- one clock. The cards surface stays above the fade.
  local backdrop_surface = UIKit.create_surface({
    title = "Wallpapers backdrop",
    namespace = "signal-de-wallpapers-backdrop",
    keyboard = false,
    can_focus = false,
    events = {},
  })
  local backdrop_area = backdrop_surface.area
  local surface = UIKit.create_surface({
    title = "Wallpapers",
    namespace = "signal-de-wallpapers",
  })
  local win, area, screen = surface.win, surface.area, surface.screen
  local SW, SH = surface.SW, surface.SH
  local screen_aspect = SW / SH

  local m = UIKit.metrics(t)
  local spacing = m.spacing
  local base_padding = m.base_padding
  local corner = m.corner
  local unit = m.gap

  -- Smaller flat horizontal carousel: previews slide left/right with slight
  -- overlap and the selected card sits slightly forward/zoomed (no rotation).
  -- GTK3 backs fractional-scale outputs with an integer scale factor surface;
  -- render/cache card thumbnails at device resolution so -- at rest -- they
  -- blit 1:1 instead of being resampled every frame.
  local device_scale = math.max(1, math.floor(area:get_scale_factor() + 0.5))
  local card_h = math.floor(SH * WP.CARD_HEIGHT_RATIO / 2) * 2
  local card_w = math.floor(card_h * screen_aspect / 2) * 2
  local card_px_w = card_w * device_scale
  local card_px_h = card_h * device_scale
  local screen_px_w = SW * device_scale
  local raw = T.load_raw()
  local current = (opts.current and opts.current ~= "" and WP.expand(opts.current))
    or raw.wallpaper
  local wp_mode = raw.wallpaper_mode or "fill"
  local wp_bg = t.bg or "#000000"
  local card_spec = {
    card_w = card_w, card_h = card_h,
    device_scale = device_scale,
    card_px_w = card_px_w, card_px_h = card_px_h,
    screen_w = SW, screen_px_w = screen_px_w,
    mode = wp_mode, bg = wp_bg,
  }
  -- Five cards fit across the deck: selected + two progressively smaller
  -- neighbors on each side.
  local MAX_VISIBLE_CARDS = 5
  local card_step = card_w * 0.60
  local gap = math.max(spacing * 3, 28)
  local plus_r = math.max(18, math.floor(base_padding * 2))
  local total_h = card_h + gap + 2 * plus_r
  local top = math.floor((SH - total_h) / 2)
  local deck_cy = top + card_h / 2
  local plus_cy = top + card_h + gap + plus_r
  local cx = SW / 2

  local wallpapers = WP.list(current)
  local thumbs = {}
  local thumb_surfaces = {}
  local thumb_mips = {}
  local thumb_paths = {}
  local MIP_SCALES = WP.CARD_MIP_FACTORS
  local closing = false

  local function load_pb_file(path)
    if not path then return nil end
    local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file, path)
    if ok and pb then return pb end
    return nil
  end

  local function set_thumb(path, pb, tp)
    thumb_paths[path] = tp
    if pb then
      local ok_s, surf = pcall(Gdk.cairo_surface_create_from_pixbuf, pb, 0, nil)
      if ok_s and surf then
        thumb_surfaces[path] = surf
        thumbs[path] = true
        -- Neighbor 0.9x/0.8x surfaces are pre-generated during wallpaper
        -- prepare (install/add); load them directly instead of scaling on
        -- first display. Fall back to in-memory scaling for older caches.
        if pb:get_width() == card_px_w and pb:get_height() == card_px_h then
          local mips = { [1.0] = surf }
          for _, factor in ipairs(MIP_SCALES) do
            if factor < 1 then
              local mip_path = WP.card_thumbnail_path(path, card_spec, factor)
              local mpb = load_pb_file(mip_path)
              local ms = nil
              if mpb then
                local ok_m, got = pcall(Gdk.cairo_surface_create_from_pixbuf,
                  mpb, 0, nil)
                if ok_m then ms = got end
              end
              if not ms then
                local mw, mh = WP.card_thumbnail_dims(card_spec, factor)
                local ok_f, scaled = pcall(function()
                  local sb = pb:scale_simple(mw, mh,
                    GdkPixbuf.InterpType.BILINEAR)
                  return Gdk.cairo_surface_create_from_pixbuf(sb, 0, nil)
                end)
                if ok_f then ms = scaled end
              end
              if ms then mips[factor] = ms end
            end
          end
          thumb_mips[path] = mips
        else
          thumb_mips[path] = nil
        end
      else
        thumbs[path] = pb
        thumb_mips[path] = nil
      end
    else
      thumbs[path] = false
      thumb_mips[path] = nil
    end
  end

  local deck_thumb_pending = {}

  local function queue_draw_deck()
    if closing then return end
    local aw = area:get_allocated_width()
    local ah = area:get_allocated_height()
    if aw <= 0 or ah <= 0 then area:queue_draw(); return end
    local margin = math.ceil(card_h * 0.06) + 8
    local y0 = math.max(0, math.floor(top) - margin)
    local y1 = math.min(ah, math.ceil(top + card_h) + margin)
    area:queue_draw_area(0, y0, aw, math.max(1, y1 - y0))
  end

  local function queue_draw_spinner()
    if closing then return end
    local r = math.ceil(plus_r * 3)
    area:queue_draw_area(
      math.floor(cx - r), math.floor(plus_cy - r),
      math.ceil(r * 2), math.ceil(r * 2))
  end

  local function queue_deck_thumb(path)
    if deck_thumb_pending[path] then return end
    local exact = WP.thumbnail_card_path(path, card_px_w, card_px_h,
      wp_mode, wp_bg, screen_px_w)
    if not exact then return end
    if U.exists(exact) then
      local pb = load_pb_file(exact)
      if pb then set_thumb(path, pb, exact); queue_draw_deck() end
      return
    end
    deck_thumb_pending[path] = true
    local bin = S.ROOT .. "/bin/signal-de-wallpaper"
    if U.exists(bin) then
      U.mkdir(S.LOGS)
      local log = S.LOGS .. "/wallpaper-thumb.log"
      os.execute("setsid " .. U.shell_quote(bin) ..
        " --thumb-card " .. U.shell_quote(path) ..
        " --width " .. tostring(card_px_w) ..
        " --height " .. tostring(card_px_h) ..
        " --mode " .. U.shell_quote(wp_mode) ..
        " --bg " .. U.shell_quote(wp_bg) ..
        " --screen-width " .. tostring(screen_px_w) ..
        " >> " .. U.shell_quote(log) .. " 2>&1 < /dev/null &")
    end
    local tries = 0
    local function poll()
      if closing then deck_thumb_pending[path] = nil; return false end
      tries = tries + 1
      if U.exists(exact) then
        deck_thumb_pending[path] = nil
        local pb = load_pb_file(exact)
        if pb then set_thumb(path, pb, exact); queue_draw_deck() end
        return false
      end
      if tries >= 120 then deck_thumb_pending[path] = nil; return false end
      return true
    end
    GLib.timeout_add(GLib.PRIORITY_LOW, 50, poll)
  end

  local function load_thumb(path)
    if thumbs[path] ~= nil then return thumbs[path] end
    local exact = WP.thumbnail_card_path(path, card_px_w, card_px_h,
      wp_mode, wp_bg, screen_px_w)
    if exact and U.exists(exact) then
      local pb = load_pb_file(exact)
      if pb then set_thumb(path, pb, exact); queue_draw_deck(); return pb end
    end
    -- Never block the first frame on ImageMagick: show the standard preview
    -- if it already exists and queue/prepare the exact card-size render in the
    -- background.
    local prev = WP.thumbnail_path(path)
    local pb = load_pb_file(prev)
    if pb then
      set_thumb(path, pb, prev)
      queue_deck_thumb(path)
      return pb
    end
    queue_deck_thumb(path)
    thumbs[path] = false
    return nil
  end

  local selected_index = 1
  local cur_canon = current and WP.expand(current) or nil
  if cur_canon then
    for i, p in ipairs(wallpapers) do
      if p == cur_canon then selected_index = i; break end
    end
  end
  local selected = selected_index
  local slots = build_slots(#wallpapers, selected)
  local function preload_near(index, radius)
    local n = #wallpapers
    if n == 0 then return end
    for offset = -(radius or 2), (radius or 2) do
      local idx = ((index - 1 + offset) % n) + 1
      load_thumb(wallpapers[idx])
    end
  end
  preload_near(selected, 2)
  local offset = 0
  local offset_from, offset_to = 0, 0
  -- Target ~15 frames at 60 Hz for the slide/zoom transition.
  local TARGET_ZOOM_FRAMES = 15
  local ZOOM_FRAME_SECONDS = 1 / 60
  local ZOOM_DURATION = TARGET_ZOOM_FRAMES * ZOOM_FRAME_SECONDS
  local anim_start, anim_dur = 0, ZOOM_DURATION
  local anim_gen = 0
  local result_action = nil
  local hit_cards = {}
  local plus_hover = false
  local plus_hit = nil
  local minus_hover = false
  local minus_hit = nil
  local random_hover = false
  local random_hit = nil
  local hover_card_index = nil
  math.randomseed(os.time() + math.floor((os.clock() or 0) * 1000000))
  local picker_open = false
  local picker_poll_id = nil
  local picker_result_file = S.CACHE .. "/file-picker-result"
  local picker_ready_file = S.CACHE .. "/file-picker-ready"
  local picker_pid_file = S.CACHE .. "/file-picker.pid"
  local preview_done_path = wallpapers[selected]
  local preview_job_active = false
  local preview_job_path = nil
  local PREVIEW_SETTLE_MS = 600
  local preview_pending_path = nil
  local preview_debounce_id = nil
  local preview_next_id = nil
  local preview_poll_id = nil
  local preview_done_file = S.CACHE .. "/wallpaper-preview.done"
  local preview_prepare_file = S.CACHE .. "/wallpaper-preview-prepare.done"
  local pending_finish = nil
  local preview_loading = false
  local preview_show_dots = false
  local preview_dots_alpha = 0
  local preview_loading_start = 0
  local preview_indicator_id = nil
  local preview_fade_id = nil
  local preview_niri_held = false
  local loading_tick_id = nil
  local anim_tick_id = nil
  -- Scrim: 75% appearance-matched colour over the compositor-blurred desktop
  -- (see the layer-rule for signal-de-wallpapers-backdrop). Drawn on the
  -- backdrop surface and kept static: the Niri theme fade covers that surface
  -- along with the desktop, so the fade is single-clock and smooth. The
  -- light/dark base follows the actual current theme (not the early preview
  -- palette).
  local SCRIM_MAX = 0.75
  local function theme_is_light(theme)
    local r, g, b = hex_rgb((theme or {}).bg or "#000000")
    return (0.2126 * r + 0.7152 * g + 0.0722 * b) > 0.5
  end
  local scrim_light = theme_is_light(t)

  local function draw_scrim(cr, W, H)
    local c = scrim_light and 1.0 or 0.0
    cr:set_source_rgba(c, c, c, SCRIM_MAX)
    cr:rectangle(0, 0, W, H)
    cr:fill()
  end
  backdrop_area.on_draw = function(_, cr)
    local alloc = backdrop_area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)
    draw_scrim(cr, W, H)
    return true
  end

  local function clear_preview_timers()
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    if preview_next_id then
      pcall(GLib.source_remove, preview_next_id)
      preview_next_id = nil
    end
  end

  local function finish_now(action, opts)
    if closing then return end
    closing = true
    result_action = action
    clear_preview_timers()
    if preview_poll_id then
      pcall(GLib.source_remove, preview_poll_id)
      preview_poll_id = nil
    end
    if preview_indicator_id then
      pcall(GLib.source_remove, preview_indicator_id)
      preview_indicator_id = nil
    end
    if preview_fade_id then
      pcall(GLib.source_remove, preview_fade_id)
      preview_fade_id = nil
    end
    if preview_niri_held then
      if not (opts and opts.skip_reveal) then
        Fade.action({ "signal-fade-in" })
      end
      preview_niri_held = false
    end
    Gtk.main_quit()
  end

  local function finish(action)
    if closing then return end
    if preview_job_active then
      -- Let the active full-theme preview finish cleanly before applying a
      -- confirmed choice, so the CLI sees the final selected wallpaper.
      pending_finish = { action = action }
      preview_pending_path = nil
      clear_preview_timers()
      return
    end
    finish_now(action)
  end

  local close_keep_selection
  UI.on_close(function()
    if close_keep_selection then close_keep_selection() else finish(nil) end
  end)

  local function update_selector_theme()
    local ok, nt = pcall(T.load)
    if ok and nt then
      for _, k in ipairs(T.COLOR_VARS or {}) do
        if nt[k] then t[k] = nt[k] end
      end
      t.bg = nt.bg or t.bg
      wp_bg = t.bg or wp_bg
      scrim_light = theme_is_light(nt)
      backdrop_area:queue_draw()
      area:queue_draw()
    end
  end

  -- Show the loading spinner in the target wallpaper's accent before the
  -- background preview worker finishes rendering the full theme.
  local function apply_preview_theme_early(path)
    if not path then return end
    local raw = T.load_raw()
    if raw.theme_mode ~= "auto" then return end
    local ok_a, Auto = pcall(require, "signal.autotheme")
    if not ok_a or not Auto or not Auto._read_cached_palette then return end
    local ok_p, pal = pcall(Auto._read_cached_palette, path,
      raw.appearance or "auto", raw.palette_variant or "default")
    if not ok_p or not pal then return end
    for _, k in ipairs(T.COLOR_VARS or {}) do
      if pal[k] then t[k] = pal[k] end
    end
    t.bg = pal.bg or t.bg
    t.is_dark = pal.appearance ~= "light"
  end

  local function loading_tick()
    if closing or not preview_loading or not preview_show_dots then
      loading_tick_id = nil
      return false
    end
    queue_draw_spinner()
    return true
  end

  local function ensure_loading_tick()
    if loading_tick_id or closing or not preview_loading or not preview_show_dots then return end
    loading_tick_id = area:add_tick_callback(function() return loading_tick() end)
  end

  local function now_seconds()
    return GLib.get_monotonic_time() / 1000000
  end

  local function schedule_niri_fade_in(delay_ms)
    if preview_fade_id then
      pcall(GLib.source_remove, preview_fade_id)
      preview_fade_id = nil
    end
    if not preview_niri_held then return end
    preview_fade_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, delay_ms or 35, function()
      preview_fade_id = nil
      if closing then return false end
      if not preview_niri_held then return false end
      Fade.action({ "signal-fade-in" })
      preview_niri_held = false
      return false
    end)
  end

  local function reveal_fast()
    if closing then return end
    preview_loading = false
    preview_show_dots = false
    preview_dots_alpha = 0
    area:queue_draw()
    if preview_niri_held then
      -- Ensure the initial fade-out has finished before fading the new
      -- background/windows back in; allow a couple of frames for the redraw.
      local now = now_seconds()
      local done_at = preview_loading_start + Fade.THEME_FADE_OUT_MS / 1000 + 0.04
      local delay_ms = math.max(35, math.ceil(math.max(0, done_at - now) * 1000))
      schedule_niri_fade_in(delay_ms)
    end
  end

  local function rebase_slots()
    local n = #wallpapers
    for i = 1, n do
      slots[i] = (slots[i] or 0) + offset_to
    end
    slots[selected] = 0
    offset = 0
    offset_from, offset_to = 0, 0
  end

  local start_preview_job
  local preview_selected_if_needed
  local start_apply_phase
  local spawn_apply_direct
  local preview_phase = nil

  local function stop_loading_indicator()
    preview_loading = false
    preview_show_dots = false
    preview_dots_alpha = 0
    if preview_indicator_id then
      pcall(GLib.source_remove, preview_indicator_id)
      preview_indicator_id = nil
    end
  end

  local function start_loading_indicator()
    preview_show_dots = false
    preview_dots_alpha = 0
    if preview_indicator_id then
      pcall(GLib.source_remove, preview_indicator_id)
      preview_indicator_id = nil
    end
    preview_indicator_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 750, function()
      preview_indicator_id = nil
      if closing or not preview_loading or not preview_job_active then return false end
      preview_show_dots = true
      preview_dots_alpha = 1
      ensure_loading_tick()
      queue_draw_spinner()
      return false
    end)
  end

  local function start_preview_poll(path, phase, done_file)
    if preview_poll_id then
      pcall(GLib.source_remove, preview_poll_id)
      preview_poll_id = nil
    end
    local started = GLib.get_monotonic_time()
    preview_poll_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 30, function()
      if not preview_job_active or preview_phase ~= phase then
        preview_poll_id = nil
        return false
      end
      local elapsed = (GLib.get_monotonic_time() - started) / 1000000
      if U.exists(done_file) or elapsed >= 30 then
        preview_poll_id = nil
        os.remove(done_file)
        if phase == "prepare" then
          -- Theme preparation finished (no visible change happened yet).
          -- Only now fade everything to black, then apply under the fade.
          local want = selected and wallpapers[selected] or nil
          if preview_pending_path and preview_pending_path ~= path then
            local next_path = preview_pending_path
            preview_pending_path = nil
            start_preview_job(next_path, true)
            return false
          end
          if want ~= path and not pending_finish then
            -- Selection moved back to the already-shown wallpaper.
            preview_pending_path = nil
            preview_job_active = false
            preview_job_path = nil
            preview_phase = nil
            stop_loading_indicator()
            area:queue_draw()
            preview_selected_if_needed()
            return false
          end
          preview_pending_path = nil
          start_apply_phase(path)
          return false
        end
        -- Apply phase done: theme is fully applied under the black fade.
        preview_job_active = false
        preview_job_path = nil
        preview_phase = nil
        preview_done_path = path
        update_selector_theme()
        stop_loading_indicator()
        if pending_finish then
          local action = pending_finish.action
          pending_finish = nil
          -- Keep the fade held while the CLI applies the final selection.
          finish_now(action)
          return false
        end
        if preview_fade_id then
          pcall(GLib.source_remove, preview_fade_id)
          preview_fade_id = nil
        end
        reveal_fast()
        local want = selected and wallpapers[selected] or nil
        if want and want ~= preview_done_path then
          preview_selected_if_needed()
        end
        area:queue_draw()
        return false
      end
      return true
    end)
  end

  start_apply_phase = function(path)
    preview_phase = "apply"
    preview_job_path = path
    local now = now_seconds()
    preview_loading_start = now
    -- Fade everything except the cards to black. Waybar, windows and the
    -- backdrop surface (blur + scrim) fade on the compositor clock; only
    -- layers with the keep-above-fade rule (the cards surface) stay above.
    local faded = false
    local ok_fade, ev = pcall(function()
      return Fade.action({ "signal-fade-out" })
    end)
    if ok_fade and ev then faded = true end
    local spawn_apply = function()
      if closing then return end
      U.mkdir(S.CACHE)
      os.remove(preview_done_file)
      local ok, started = pcall(opts.on_preview, path, preview_done_file)
      if not ok or not started then
        preview_job_active = false
        preview_job_path = nil
        preview_phase = nil
        stop_loading_indicator()
        update_selector_theme()
        if preview_niri_held then
          Fade.action({ "signal-fade-in" })
          preview_niri_held = false
        end
        area:queue_draw()
        io.stderr:write("signal-de-wallpapers: could not start preview: " ..
          tostring(started) .. "\n")
        notify("Could not preview wallpaper")
        if pending_finish then
          local action = pending_finish.action
          pending_finish = nil
          finish_now(action)
        end
        return
      end
      start_preview_poll(path, "apply", preview_done_file)
    end
    if faded then
      preview_niri_held = true
      -- Wait until the fade-out is complete (fully black) before touching any
      -- live theme config, so the whole change lands behind black.
      if preview_fade_id then
        pcall(GLib.source_remove, preview_fade_id)
        preview_fade_id = nil
      end
      preview_fade_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT,
        Fade.THEME_FADE_OUT_MS + 40, function()
          preview_fade_id = nil
          if closing then return false end
          spawn_apply()
          return false
        end)
    else
      spawn_apply()
    end
  end

  -- Start preparing the target theme in the background; the screen does not
  -- change (no fade) until the full theme is ready.
  start_preview_job = function(path, already_loading)
    if closing or not path or not opts.on_preview then return end
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    if preview_next_id then
      pcall(GLib.source_remove, preview_next_id)
      preview_next_id = nil
    end
    preview_pending_path = nil
    apply_preview_theme_early(path)
    preview_job_active = true
    preview_job_path = path
    preview_phase = "prepare"
    local now = now_seconds()
    preview_loading_start = now
    preview_loading = true
    start_loading_indicator()
    area:queue_draw()
    U.mkdir(S.CACHE)
    os.remove(preview_prepare_file)
    local ok, started = false, "no prepare step"
    if opts.on_prepare then
      ok, started = pcall(opts.on_prepare, path, preview_prepare_file)
    end
    if not ok or not started then
      -- No prepare callback available: go straight to applying (with fade).
      spawn_apply_direct(path)
      return
    end
    start_preview_poll(path, "prepare", preview_prepare_file)
  end

  spawn_apply_direct = function(path)
    if closing then return end
    preview_job_active = true
    preview_job_path = path
    preview_phase = "apply"
    U.mkdir(S.CACHE)
    os.remove(preview_done_file)
    local ok, started = pcall(opts.on_preview, path, preview_done_file)
    if not ok or not started then
      preview_job_active = false
      preview_job_path = nil
      preview_phase = nil
      stop_loading_indicator()
      area:queue_draw()
      return
    end
    start_preview_poll(path, "apply", preview_done_file)
  end

  preview_selected_if_needed = function()
    if closing then return end
    local path = selected and wallpapers[selected] or nil
    if not path or not opts.on_preview then return end
    if path == preview_done_path and not preview_job_active then return end
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    -- Debounce rapid left/right changes so only the settled card triggers a
    -- full wallpaper/theme prepare and swap.
    preview_debounce_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, PREVIEW_SETTLE_MS, function()
      preview_debounce_id = nil
      if closing or picker_open or anim_tick_id then return false end
      local want = selected and wallpapers[selected] or nil
      if not want then return false end
      if preview_job_active then
        if want == preview_job_path then preview_pending_path = nil
        else preview_pending_path = want end
      elseif want ~= preview_done_path then
        start_preview_job(want)
      end
      return false
    end)
  end

  local function start_anim_tick()
    if anim_tick_id or closing then return end
    anim_tick_id = area:add_tick_callback(function()
      if closing then anim_tick_id = nil; return false end
      local now = GLib.get_monotonic_time() / 1000000
      local p = math.max(0, math.min(1, (now - anim_start) / anim_dur))
      local eased = 1 - (1 - p) * (1 - p) * (1 - p)
      offset = offset_from + (offset_to - offset_from) * eased
      if p >= 1 then
        offset = offset_to
        anim_tick_id = nil
        rebase_slots()
        queue_draw_deck()
        preview_selected_if_needed()
        return false
      end
      queue_draw_deck()
      return true
    end)
  end

  local function animate_selection(new_sel)
    local n = #wallpapers
    if n <= 1 then return end
    if new_sel == selected and offset_to == 0 and not (offset ~= 0) then return end
    -- Any new selection cancels a pending preview load; wait until the user
    -- stops moving and the slide settles.
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    preload_near(new_sel, 2)
    if n == 2 then
      -- Static two-card layout: just swap which card is selected/zoomed.
      selected = new_sel
      queue_draw_deck()
      preview_selected_if_needed()
      return
    end
    selected = new_sel
    offset_from = offset
    offset_to = -slots[selected]
    anim_start = GLib.get_monotonic_time() / 1000000
    anim_dur = ZOOM_DURATION
    start_anim_tick()
  end

  local function apply_selected()
    if selected and wallpapers[selected] then
      finish({ kind = "apply", path = wallpapers[selected] })
    else
      finish(nil)
    end
  end

  -- Escape, outside clicks, Enter and clicking the selected card all confirm
  -- the current selection in both modes (full previews already applied while
  -- navigating; select-only returns the selected path to the caller).
  close_keep_selection = apply_selected

  local function finish_pending_animation()
    if offset_to ~= 0 or offset ~= 0 then
      offset = offset_to or offset
      rebase_slots()
    end
  end

  local function select_relative(delta)
    local n = #wallpapers
    if n <= 1 then return end
    local new_sel = math.max(1, math.min(n, selected + delta))
    if new_sel ~= selected then animate_selection(new_sel) end
  end

  local function select_random()
    local n = #wallpapers
    if n <= 1 then return end
    local pick = math.random(1, n - 1)
    if pick >= selected then pick = pick + 1 end
    animate_selection(pick)
  end

  local function picker_add(path)
    local ok_add, res = WP.add(path)
    if not ok_add then
      notify(tostring(res))
      return
    end
    -- WP.add already queued background cache preparation.
    local cur = T.load_raw().wallpaper
    wallpapers = WP.list(cur)
    load_thumb(res)
    local idx = 1
    for i, p in ipairs(wallpapers) do
      if p == res then idx = i; break end
    end
    selected = idx
    slots = build_slots(#wallpapers, selected)
    offset = 0
    offset_from, offset_to = 0, 0
    anim_gen = anim_gen + 1
    area:queue_draw()
    preview_selected_if_needed()
  end

  local function show_selector_window()
    if not win or closing then return end
    win:show_all()
    GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
      if closing then return false end
      area:grab_focus()
      area:queue_draw()
      return false
    end)
  end

  local function finish_picker(path)
    if picker_poll_id then
      pcall(GLib.source_remove, picker_poll_id)
      picker_poll_id = nil
    end
    local was_open = picker_open
    picker_open = false
    os.remove(picker_result_file)
    os.remove(picker_ready_file)
    os.remove(picker_pid_file)
    if was_open then show_selector_window() end
    if path and path ~= "" then
      picker_add(path)
    elseif was_open then
      area:queue_draw()
    end
  end

  local function open_picker()
    if picker_open or closing then return end
    finish_pending_animation()
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    plus_hover = false
    minus_hover = false
    random_hover = false
    hover_card_index = nil
    local bin = S.ROOT .. "/bin/signal-de-file-picker"
    if not U.exists(bin) then
      notify("File picker is not installed")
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
    picker_open = true
    local hidden = false
    local started = GLib.get_monotonic_time()
    picker_poll_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 50, function()
      if closing then
        picker_poll_id = nil
        return false
      end
      if not hidden and U.exists(picker_ready_file) then
        if win then win:hide() end
        hidden = true
      end
      if U.exists(picker_result_file) then
        local text = U.read(picker_result_file) or ""
        local first = text:match("^[^\n]*") or ""
        picker_poll_id = nil
        finish_picker(U.trim(first))
        return false
      end
      local pid = tonumber(U.read(picker_pid_file) or "")
      if pid then
        if not U.exists("/proc/" .. tostring(pid)) then
          picker_poll_id = nil
          finish_picker(nil)
          return false
        end
      elseif (GLib.get_monotonic_time() - started) / 1000000 > 5 then
        picker_poll_id = nil
        finish_picker(nil)
        return false
      end
      return true
    end)
  end

  local function remove_selected()
    local path = selected and wallpapers[selected] or nil
    if not path then return end
    if #wallpapers <= 1 then
      notify("Keep at least one wallpaper")
      return
    end
    local cur_before = WP.expand(T.load_raw().wallpaper)
    local was_current = (cur_before == path) or (preview_done_path == path)
    local ok_rm, err = WP.remove(path)
    if not ok_rm then
      notify(tostring(err))
      return
    end
    thumbs[path] = nil
    thumb_surfaces[path] = nil
    thumb_mips[path] = nil
    thumb_paths[path] = nil
    local cur = T.load_raw().wallpaper
    wallpapers = WP.list(cur)
    if #wallpapers == 0 then
      finish(nil)
      return
    end
    selected = math.max(1, math.min(#wallpapers, selected))
    slots = build_slots(#wallpapers, selected)
    offset = 0
    offset_from, offset_to = 0, 0
    anim_gen = anim_gen + 1
    if was_current then
      preview_done_path = nil
    end
    if preview_debounce_id then
      pcall(GLib.source_remove, preview_debounce_id)
      preview_debounce_id = nil
    end
    area:queue_draw()
    preview_selected_if_needed()
  end

  local function draw_image_card(cr, i, d)
    local pb = thumbs[wallpapers[i]]
    local n = #wallpapers
    local absd = math.abs(d)
    -- Discrete position-based sizes: no per-frame zoom interpolation. Each
    -- size matches a pre-generated thumbnail exactly.
    local pos = i - selected
    local scale = 1.0
    if n == 2 then
      if i ~= selected then scale = 0.8 end
      pos = (i == selected) and 0 or 1
    elseif math.abs(pos) == 1 then
      scale = 0.9
    elseif math.abs(pos) >= 2 then
      scale = 0.8
    end
    -- Hover snaps directly to the next half-step cached size up (no
    -- intermediate zoom animation frames).
    if hover_card_index == i and scale < 1.0 then
      if scale <= 0.8 then
        scale = 0.85
      elseif scale <= 0.9 then
        scale = 0.95
      end
    end
    local alpha = 1
    if absd > 2 then alpha = math.max(0, 3 - absd) end
    if alpha <= 0.001 then return end
    local x = math.floor(cx + d * card_step + 0.5)
    local y = math.floor(deck_cy + 0.5)
    local w, h = card_w, card_h

    cr:save()
    cr:translate(x, y)
    cr:scale(scale, scale)
    cr:new_path()
    rounded_rect(cr, -w / 2, -h / 2, w, h, corner)
    cr:clip()
    local painted = false
    local surf = thumb_surfaces[wallpapers[i]]
    local mips = thumb_mips[wallpapers[i]]
    local chosen, exact = surf, false
    if mips and mips[scale] then
      chosen, exact = mips[scale], true
    end
    if chosen then
      painted = true
      local sw, sh = chosen:get_width(), chosen:get_height()
      cr:save()
      cr:translate(-w / 2, -h / 2)
      cr:scale(w / sw, h / sh)
      cr:set_source_surface(chosen, 0, 0)
      pcall(function()
        local pat = cr:get_source()
        if pat and cairo.Filter then
          if exact then
            pat:set_filter(cairo.Filter.NEAREST)
          elseif cairo.Filter.BILINEAR then
            pat:set_filter(cairo.Filter.BILINEAR)
          end
        end
      end)
      if alpha >= 0.999 then cr:paint() else cr:paint_with_alpha(alpha) end
      cr:restore()
    elseif type(pb) == "table" or type(pb) == "userdata" then
      painted = true
      local pw, ph = pb:get_width(), pb:get_height()
      cr:save()
      cr:translate(-w / 2, -h / 2)
      cr:scale(w / pw, h / ph)
      Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
      if alpha >= 0.999 then cr:paint() else cr:paint_with_alpha(alpha) end
      cr:restore()
    end
    if not painted then
      set_color(cr, t.surface_alt, alpha)
      cr:paint()
    end
    cr:restore()

    -- Keep hit regions at the base card size so hover growth cannot cause
    -- the pointer to oscillate in and out of the card.
    hit_cards[#hit_cards + 1] = {
      index = i, x = x, y = y, w = w, h = h, absd = absd,
    }
  end

  local function draw_spinner(cr, sx, sy, radius, angle, alpha)
    local lw = math.max(2, math.floor(radius * 0.22 + 0.5))
    cr:new_path()
    cr:arc(sx, sy, radius, 0, 2 * math.pi)
    set_color(cr, t.border, 0.28 * alpha)
    cr:set_line_width(lw)
    cr:stroke()
    local a0 = angle
    local a1 = angle + math.pi * 1.45
    cr:new_path()
    cr:arc(sx, sy, radius, a0, a1)
    set_color(cr, t.accent, alpha)
    cr:set_line_width(lw)
    pcall(function() cr:set_line_cap(cairo.LineCap.ROUND) end)
    cr:stroke()
    -- Arrowhead at the leading end of the arc.
    local ex, ey = sx + math.cos(a1) * radius, sy + math.sin(a1) * radius
    local tx, ty = -math.sin(a1), math.cos(a1)
    local rx, ry = math.cos(a1), math.sin(a1)
    local size = radius * 0.48
    cr:new_path()
    cr:move_to(ex + tx * size, ey + ty * size)
    cr:line_to(ex + rx * size * 0.8, ey + ry * size * 0.8)
    cr:line_to(ex - rx * size * 0.8, ey - ry * size * 0.8)
    cr:close_path()
    set_color(cr, t.accent, alpha)
    cr:fill()
  end

  local function draw(_, cr)
    local alloc = area:get_allocation()
    local W, H = alloc.width, alloc.height
    if W <= 0 or H <= 0 then return true end
    cr:save()
    cr:set_operator(cairo.Operator.CLEAR)
    cr:paint()
    cr:restore()
    cr:set_operator(cairo.Operator.OVER)

    local now_sec = now_seconds()

    -- Keep layout synced to actual layer surface size.
    if W ~= SW or H ~= SH then
      -- geometry computed at startup for the current output; use actual sizes
      -- for centering without regenerating thumbnails.
      cx = W / 2
    end

    local n = #wallpapers
    hit_cards = {}
    local candidates = {}
    local max_d = (W / 2 + card_w) / card_step + 0.25
    for i = 1, n do
      local d = (slots[i] or 0) + offset
      if math.abs(d) <= max_d then candidates[#candidates + 1] = { i = i, d = d } end
    end
    table.sort(candidates, function(a, b)
      return math.abs(a.d) < math.abs(b.d)
    end)
    local draw_list = {}
    for i = 1, math.min(#candidates, MAX_VISIBLE_CARDS) do draw_list[i] = candidates[i] end
    table.sort(draw_list, function(a, b)
      local a_sel, b_sel = a.i == selected, b.i == selected
      if a_sel ~= b_sel then return not a_sel end
      return math.abs(a.d) > math.abs(b.d)
    end)
    for _, entry in ipairs(draw_list) do
      load_thumb(wallpapers[entry.i])
    end
    for _, entry in ipairs(draw_list) do
      draw_image_card(cr, entry.i, entry.d)
    end
    table.sort(hit_cards, function(a, b)
      local a_sel, b_sel = a.index == selected, b.index == selected
      if a_sel ~= b_sel then return a_sel end
      return a.absd < b.absd
    end)

    -- Add (+), remove (-), and random buttons or the loading spinner beneath
    -- the stack.
    local control_sep = plus_r * 2 + math.max(spacing * 2, 20)
    local plus_x = cx + control_sep
    local minus_x = cx - control_sep
    local random_x = cx
    local py = plus_cy
    if preview_loading then
      -- Controls disappear as soon as a preview starts loading; the spinner
      -- itself appears after the short delay and explicitly names the work.
      plus_hit = nil
      minus_hit = nil
      random_hit = nil
      plus_hover = false
      minus_hover = false
      random_hover = false
      if preview_show_dots then
        local radius = math.max(14, math.floor(plus_r * 0.95))
        local angle = (now_sec - preview_loading_start) * 4.8
        draw_spinner(cr, cx, py, radius, angle, preview_dots_alpha)
        local m = UIKit.metrics(t)
        local desc = make_desc(t.font, math.max(9, m.base_font - 1), false)
        local layout, tw, th = layout_text(cr, "Preparing theme…", desc)
        local ty = math.min(H - th - m.gap, py + radius + math.max(6, m.tight))
        draw_text(cr, layout, math.floor(cx - tw / 2 + 0.5), ty,
          t.muted, 0.88 * preview_dots_alpha)
      end
    else
      plus_hit = not select_only and { x = plus_x, y = py, r = plus_r } or nil
      minus_hit = not select_only and { x = minus_x, y = py, r = plus_r } or nil
      random_hit = { x = random_x, y = py, r = plus_r }
      local function draw_round_control(x, hover, kind)
        cr:new_path()
        cr:arc(x, py, plus_r, 0, 2 * math.pi)
        if hover then
          set_color(cr, t.accent, 0.95)
          cr:fill_preserve()
          cr:set_line_width(1)
          set_color(cr, t.accent, 1)
          cr:stroke()
        else
          set_color(cr, t.surface_alt, 0.88)
          cr:fill_preserve()
          cr:set_line_width(1)
          set_color(cr, t.border, 1)
          cr:stroke()
        end
        local ink = hover and t.accent_fg or t.accent
        set_color(cr, ink, 1)
        if kind == "die" then
          local ds = math.floor(plus_r * 0.92)
          local half = ds / 2
          cr:new_path()
          rounded_rect(cr, x - half, py - half, ds, ds,
            math.max(3, math.floor(plus_r * 0.22)))
          cr:set_line_width(math.max(2, math.floor(plus_r / 7 + 0.5)))
          cr:stroke()
          local off = math.floor(ds * 0.26)
          local pr = math.max(1.2, plus_r * 0.08)
          for _, p in ipairs({
            { -off, -off }, { off, -off }, { 0, 0 },
            { -off, off }, { off, off },
          }) do
            cr:new_path()
            cr:arc(x + p[1], py + p[2], pr, 0, 2 * math.pi)
            cr:fill()
          end
        else
          local arm = math.floor(plus_r * 0.42)
          cr:set_line_width(math.max(2, math.floor(plus_r / 6 + 0.5)))
          cr:move_to(x - arm, py)
          cr:line_to(x + arm, py)
          if kind == "plus" then
            cr:move_to(x, py - arm)
            cr:line_to(x, py + arm)
          end
          cr:stroke()
        end
      end
      if not select_only then
        draw_round_control(minus_x, minus_hover, "minus")
      end
      draw_round_control(random_x, random_hover, "die")
      if not select_only then
        draw_round_control(plus_x, plus_hover, "plus")
      end
    end

    return true
  end

  area.on_draw = draw

  local last_card_click = nil
  local function handle_click(x, y)
    if picker_open then return true end
    if plus_hit then
      local dx, dy = x - plus_hit.x, y - plus_hit.y
      if dx * dx + dy * dy <= (plus_hit.r + 2) * (plus_hit.r + 2) then
        open_picker()
        return true
      end
    end
    if minus_hit then
      local dx, dy = x - minus_hit.x, y - minus_hit.y
      if dx * dx + dy * dy <= (minus_hit.r + 2) * (minus_hit.r + 2) then
        remove_selected()
        return true
      end
    end
    if random_hit then
      local dx, dy = x - random_hit.x, y - random_hit.y
      if dx * dx + dy * dy <= (random_hit.r + 2) * (random_hit.r + 2) then
        select_random()
        return true
      end
    end
    for _, hit in ipairs(hit_cards) do
      if x >= hit.x - hit.w / 2 and x <= hit.x + hit.w / 2
         and y >= hit.y - hit.h / 2 and y <= hit.y + hit.h / 2 then
        local now = GLib.get_monotonic_time() / 1000000
        local double_click = select_only and last_card_click
          and now - last_card_click.time < 0.6
          and math.abs(x - last_card_click.x) < 16
          and math.abs(y - last_card_click.y) < 16
        if selected == hit.index or double_click then
          apply_selected()
        else
          if select_only then
            last_card_click = { x = x, y = y, time = now }
          end
          animate_selection(hit.index)
        end
        return true
      end
    end
    -- Clicking the transparent area outside closes the selector and keeps
    -- the currently selected wallpaper.
    close_keep_selection()
    return true
  end

  local function handle_key(event)
    local k = event.keyval
    local n = #wallpapers
    if picker_open then return false end
    if k == Gdk.KEY_Escape or k == Gdk.KEY_q then
      close_keep_selection()
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      apply_selected()
      return true
    elseif k == Gdk.KEY_Left or k == Gdk.KEY_Up then
      select_relative(-1)
      return true
    elseif k == Gdk.KEY_Right or k == Gdk.KEY_Down then
      select_relative(1)
      return true
    elseif not select_only and (k == Gdk.KEY_plus or k == Gdk.KEY_equal or k == Gdk.KEY_a) then
      open_picker()
      return true
    elseif not select_only and (k == Gdk.KEY_minus or k == Gdk.KEY_Delete or k == Gdk.KEY_BackSpace) then
      remove_selected()
      return true
    elseif k == Gdk.KEY_r then
      select_random()
      return true
    end
    return false
  end

  area.on_button_press_event = function(_, event)
    area:grab_focus()
    return handle_click(event.x, event.y)
  end
  area.on_motion_notify_event = function(_, event)
    if picker_open then return false end
    local hovered_card = nil
    for _, hit in ipairs(hit_cards) do
      if event.x >= hit.x - hit.w / 2 and event.x <= hit.x + hit.w / 2
         and event.y >= hit.y - hit.h / 2 and event.y <= hit.y + hit.h / 2 then
        hovered_card = hit.index
        break
      end
    end
    if hovered_card ~= hover_card_index then
      hover_card_index = hovered_card
      queue_draw_deck()
    end
    local hover = false
    if plus_hit then
      local dx, dy = event.x - plus_hit.x, event.y - plus_hit.y
      hover = dx * dx + dy * dy <= (plus_hit.r + 2) * (plus_hit.r + 2)
    end
    if hover ~= plus_hover then
      plus_hover = hover
      area:queue_draw()
    end
    local minus_hovered = false
    if minus_hit then
      local dx, dy = event.x - minus_hit.x, event.y - minus_hit.y
      minus_hovered = dx * dx + dy * dy <= (minus_hit.r + 2) * (minus_hit.r + 2)
    end
    if minus_hovered ~= minus_hover then
      minus_hover = minus_hovered
      area:queue_draw()
    end
    local random_hovered = false
    if random_hit then
      local dx, dy = event.x - random_hit.x, event.y - random_hit.y
      random_hovered = dx * dx + dy * dy <= (random_hit.r + 2) * (random_hit.r + 2)
    end
    if random_hovered ~= random_hover then
      random_hover = random_hovered
      area:queue_draw()
    end
    return false
  end
  area.on_scroll_event = function(_, event)
    local ds = tostring(event.direction)
    local delta = 0
    if event.direction == 0 or ds == "UP" then delta = -1
    elseif event.direction == 1 or ds == "DOWN" then delta = 1
    elseif event.direction == 4 or ds == "SMOOTH" then delta = (tonumber(event.delta_y) or 0) end
    if picker_open then return true end
    local n = #wallpapers
    if n <= 1 then return true end
    if delta > 0 then select_relative(1)
    elseif delta < 0 then select_relative(-1) end
    return true
  end
  win.on_key_press_event = function(_, event) return handle_key(event) end

  UIKit.present(backdrop_surface, {
    realize = false,
    focus = false,
    exclude_top = false,
    is_closing = function() return closing end,
    on_idle = function()
      backdrop_area:queue_draw()
    end,
  })
  UIKit.present(surface, {
    realize = false,
    exclude_top = false,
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
  -- Make sure the layer surface is actually gone before the CLI starts the
  -- restore fade/render in the same process.
  pcall(function()
    local display = Gdk.Display.get_default()
    if display then
      if display.flush then display:flush() end
      if display.sync then display:sync() end
    end
  end)
  return result_action
end

return M
