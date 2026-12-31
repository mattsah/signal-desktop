-- `signal-de-backdrop`: background layer-shell surface showing the muted, blurred
-- wallpaper copy for Niri's overview backdrop.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local GtkLayerShell = lgi.require("GtkLayerShell", "0.1")

local S = require("signal")
local T = require("signal.theme")
local B = require("signal.backdrop")

local M = {}

function M.main(args)
  args = args or {}
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-backdrop")
      print("  Internal overview backdrop surface (placed within the Niri backdrop).")
      return
    end
  end

  local dest, signature, err = B.prepare(T.load_raw(), function(line)
    io.stderr:write("signal-de-backdrop: " .. tostring(line) .. "\n")
  end)
  if not dest then
    io.stderr:write("signal-de-backdrop: " .. tostring(err) .. "\n")
    return
  end
  if B.is_current(signature, dest) then return end

  Gtk.init(nil, nil)
  GLib.set_prgname("signal-de-backdrop")
  GLib.set_application_name("Signal Backdrop")

  local ok_pb, pb = pcall(GdkPixbuf.Pixbuf.new_from_file, dest)
  if not ok_pb or not pb then
    io.stderr:write("signal-de-backdrop: could not load " .. tostring(dest) .. "\n")
    return
  end

  local screen = Gdk.Screen.get_default()
  local visual = screen:get_rgba_visual()

  local function make_window(monitor)
    local win = Gtk.Window({ title = "Signal Backdrop", type = Gtk.WindowType.TOPLEVEL })
    win:set_decorated(false)
    win:set_app_paintable(true)
    if visual then win:set_visual(visual) end
    GtkLayerShell.init_for_window(win)
    GtkLayerShell.set_namespace(win, "signal-de-backdrop")
    GtkLayerShell.set_layer(win, GtkLayerShell.Layer.BACKGROUND)
    for _, edge in ipairs({
      GtkLayerShell.Edge.LEFT, GtkLayerShell.Edge.RIGHT,
      GtkLayerShell.Edge.TOP, GtkLayerShell.Edge.BOTTOM,
    }) do
      GtkLayerShell.set_anchor(win, edge, true)
    end
    GtkLayerShell.set_keyboard_mode(win, GtkLayerShell.KeyboardMode.NONE)
    GtkLayerShell.set_exclusive_zone(win, -1)
    if monitor then
      pcall(function() GtkLayerShell.set_monitor(win, monitor) end)
    end

    local area = Gtk.DrawingArea()
    area:set_hexpand(true)
    area:set_vexpand(true)
    area.on_draw = function(_, cr)
      local alloc = area:get_allocation()
      local w, h = alloc.width, alloc.height
      if w <= 0 or h <= 0 then return true end
      local pw, ph = pb:get_width(), pb:get_height()
      cr:save()
      cr:scale(w / pw, h / ph)
      Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
      cr:paint()
      cr:restore()
      return true
    end
    win:add(area)
    return win
  end

  -- One backdrop surface per output so the blurred wallpaper covers every
  -- monitor; fall back to a single surface when monitor enumeration fails.
  local windows = {}
  local display = Gdk.Display.get_default()
  local n = 0
  if display then
    local ok, count = pcall(function() return display:get_n_monitors() end)
    if ok and type(count) == "number" then n = count end
  end
  if n > 0 then
    for i = 0, n - 1 do
      windows[#windows + 1] = make_window(display:get_monitor(i))
    end
  else
    windows[#windows + 1] = make_window(nil)
  end

  local function quit()
    B.unregister()
    Gtk.main_quit()
  end
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, function() quit(); return false end)
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 2, function() quit(); return false end)

  B.stop_old()
  B.register(signature)
  for _, win in ipairs(windows) do win:show_all() end
  Gtk.main()
  for _, win in ipairs(windows) do win:destroy() end
  B.unregister()
end

return M
