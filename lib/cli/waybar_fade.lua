-- `signal-de-waybar-fade`: snapshots the bar, waits for Waybar to reload, then
-- crossfades the old snapshot out to reveal the freshly loaded bar.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local GtkLayerShell = lgi.require("GtkLayerShell", "0.1")

local S = require("signal")
local T = require("signal.theme")
local U = require("signal.util")
local UIKit = require("signal.uikit")

local M = {}

local function touch(path)
  if path and path ~= "" then U.write(path, tostring(os.time()) .. "\n") end
end

function M.main(args)
  args = args or {}
  local ready_file, go_file, done_file = nil, nil, nil
  local prewarm = false
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--ready" then ready_file = args[i + 1]; i = i + 1
    elseif a == "--go" then go_file = args[i + 1]; i = i + 1
    elseif a == "--done" then done_file = args[i + 1]; i = i + 1
    elseif a == "--prewarm" then prewarm = true
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-waybar-fade --ready FILE --go FILE --done FILE")
      return
    end
    i = i + 1
  end

  Gtk.init(nil, nil)
  GLib.set_prgname("signal-de-waybar-fade")
  GLib.set_application_name("Signal Waybar Fade")
  if prewarm then
    Gdk.Screen.get_default()
    return
  end

  local t = T.load()
  local bar_h = math.max(1, math.floor(tonumber(t.bar_height) or 36))
  local r, g, b = UIKit.hex_rgb(t.bg or "#121315")
  local screen = Gdk.Screen.get_default()
  local sw = math.floor(screen:get_width() + 0.5)
  local own_pid = (U.read("/proc/self/stat") or ""):match("^(%d+)") or tostring(os.time())
  local snap_file = S.CACHE .. "/waybar-fade-snapshot-" .. own_pid .. ".png"
  local pb = nil
  local grim = U.which("grim")
  if grim then
    U.mkdir(S.CACHE)
    os.remove(snap_file)
    local timeout = U.which("timeout")
    local prefix = timeout and (U.shell_quote(timeout) .. " 0.35 ") or ""
    os.execute(prefix .. U.shell_quote(grim) .. " -g " ..
      U.shell_quote("0,0 " .. sw .. "x" .. bar_h) ..
      " " .. U.shell_quote(snap_file) .. " >/dev/null 2>&1")
    local ok, res = pcall(GdkPixbuf.Pixbuf.new_from_file, snap_file)
    if ok and res then pb = res end
  end

  local win = Gtk.Window({ title = "Signal Waybar Fade", type = Gtk.WindowType.TOPLEVEL })
  win:set_decorated(false)
  win:set_app_paintable(true)
  local visual = screen:get_rgba_visual()
  if visual then win:set_visual(visual) end
  GtkLayerShell.init_for_window(win)
  GtkLayerShell.set_namespace(win, "signal-de-waybar-fade")
  GtkLayerShell.set_layer(win, GtkLayerShell.Layer.OVERLAY)
  GtkLayerShell.set_anchor(win, GtkLayerShell.Edge.LEFT, true)
  GtkLayerShell.set_anchor(win, GtkLayerShell.Edge.RIGHT, true)
  GtkLayerShell.set_anchor(win, GtkLayerShell.Edge.TOP, true)
  GtkLayerShell.set_keyboard_mode(win, GtkLayerShell.KeyboardMode.NONE)
  GtkLayerShell.set_exclusive_zone(win, -1)

  local area = Gtk.DrawingArea()
  area:set_hexpand(true)
  area:set_vexpand(false)
  area:set_size_request(-1, bar_h)
  local alpha = pb and 1 or 0
  area.on_draw = function(_, cr)
    local alloc = area:get_allocation()
    local w, h = alloc.width, alloc.height
    if w <= 0 or h <= 0 then return true end
    cr:set_operator(cairo.Operator.SOURCE)
    cr:set_source_rgba(0, 0, 0, 0)
    cr:paint()
    cr:set_operator(cairo.Operator.OVER)
    if alpha <= 0 then return true end
    if pb then
      local pw, ph = pb:get_width(), pb:get_height()
      cr:save()
      cr:scale(w / pw, h / ph)
      Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
      cr:paint_with_alpha(math.min(1, alpha))
      cr:restore()
    else
      cr:set_source_rgba(r, g, b, math.min(1, alpha))
      cr:paint()
    end
    return true
  end
  win:add(area)

  local function animate(from, to, dur, on_done)
    local start = GLib.get_monotonic_time() / 1000000
    area:add_tick_callback(function()
      local now = GLib.get_monotonic_time() / 1000000
      local p = math.max(0, math.min(1, (now - start) / dur))
      local eased = p * p * (3 - 2 * p)
      alpha = from + (to - from) * eased
      if p >= 1 then
        alpha = to
        area:queue_draw()
        if on_done then on_done() end
        return false
      end
      area:queue_draw()
      return true
    end)
  end

  local function quit()
    os.remove(snap_file)
    touch(done_file)
    Gtk.main_quit()
  end

  local function wait_for_reload_signal()
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
      if not go_file or not U.exists(go_file) then return true end
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 70, function()
        animate(1, 0, 0.28, function()
          win:hide()
          quit()
        end)
        return false
      end)
      return false
    end)
  end

  win:show_all()
  -- Never leave a stale snapshot process alive if the reloading process dies.
  local started_at = GLib.get_monotonic_time()
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1000, function()
    if GLib.get_monotonic_time() - started_at > 10000000 then
      quit()
      return false
    end
    return true
  end)
  if pb then
    -- The snapshot is identical to the current bar, so show it first and only
    -- signal ready after it is mapped; the bar itself never disappears.
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 35, function()
      touch(ready_file)
      wait_for_reload_signal()
      return false
    end)
  else
    animate(0, 1, 0.14, function()
      touch(ready_file)
      wait_for_reload_signal()
    end)
  end
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, function() quit(); return false end)

  Gtk.main()
  if win then win:destroy() end
  os.remove(snap_file)
end

return M
