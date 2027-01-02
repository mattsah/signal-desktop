-- `signal-de-background-tray`: expose windowless running apps as temporary
-- StatusNotifierItems so Waybar's tray shows their app icons and clicking
-- reopens/activates the app.
local lgi = require("lgi")
local GLib = lgi.require("GLib", "2.0")
local Gio = lgi.require("Gio", "2.0")
local GObject = lgi.require("GObject", "2.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local Closure = GObject.Closure

local S = require("signal")
local U = require("signal.util")
local Apps = require("signal.apps")
local BA = require("signal.background_apps")
local TrayIcons = require("signal.tray_icons")

local M = {}

local SNI_XML = [[
<node>
  <interface name="org.kde.StatusNotifierItem">
    <method name="Activate">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <method name="SecondaryActivate">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <method name="ContextMenu">
      <arg name="x" type="i" direction="in"/>
      <arg name="y" type="i" direction="in"/>
    </method>
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="WindowId" type="i" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconPixmap" type="a(iiay)" access="read"/>
    <property name="IconThemePath" type="s" access="read"/>
    <property name="ItemIsMenu" type="b" access="read"/>
    <property name="Menu" type="o" access="read"/>
    <signal name="NewIcon"/>
    <signal name="NewTitle"/>
    <signal name="NewStatus"/>
    <signal name="NewToolTip"/>
  </interface>
</node>
]]

local MENU_XML = [[
<node>
  <interface name="com.canonical.dbusmenu">
    <method name="GetLayout">
      <arg type="i" name="parentId" direction="in"/>
      <arg type="i" name="recursionDepth" direction="in"/>
      <arg type="as" name="propertyNames" direction="in"/>
      <arg type="u" name="revision" direction="out"/>
      <arg type="(ia{sv}av)" name="layout" direction="out"/>
    </method>
    <method name="GetGroupProperties">
      <arg type="ai" name="ids" direction="in"/>
      <arg type="as" name="propertyNames" direction="in"/>
      <arg type="a(ia{sv})" name="properties" direction="out"/>
    </method>
    <method name="GetProperty">
      <arg type="i" name="id" direction="in"/>
      <arg type="s" name="name" direction="in"/>
      <arg type="v" name="value" direction="out"/>
    </method>
    <method name="Event">
      <arg type="i" name="id" direction="in"/>
      <arg type="s" name="eventId" direction="in"/>
      <arg type="v" name="data" direction="in"/>
      <arg type="u" name="timestamp" direction="in"/>
    </method>
    <method name="EventGroup">
      <arg type="a(isvu)" name="events" direction="in"/>
      <arg type="ai" name="idErrors" direction="out"/>
    </method>
    <method name="AboutToShow">
      <arg type="i" name="id" direction="in"/>
      <arg type="b" name="needUpdate" direction="out"/>
    </method>
    <method name="AboutToShowGroup">
      <arg type="ai" name="ids" direction="in"/>
      <arg type="ai" name="updatesNeeded" direction="out"/>
      <arg type="ai" name="idErrors" direction="out"/>
    </method>
    <signal name="ItemsPropertiesUpdated">
      <arg type="a(ia{sv})" name="updatedProps"/>
      <arg type="a(ias)" name="removedProps"/>
    </signal>
    <signal name="LayoutUpdated">
      <arg type="u" name="revision"/>
      <arg type="i" name="parent"/>
    </signal>
    <signal name="ItemActivationRequested">
      <arg type="i" name="id"/>
      <arg type="u" name="timestamp"/>
    </signal>
    <property name="Version" type="u" access="read"/>
    <property name="TextDirection" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconThemePath" type="as" access="read"/>
  </interface>
</node>
]]

local POLL_MS = 1500
local RELOAD_POLLS = 40
local PID_FILE = S.CACHE .. "/ui/background-tray.pid"
local SEEN_FILE = S.CACHE .. "/ui/background-tray-seen"
local ICON_THEME_PATH = S.HOME .. "/.local/share/icons"
local PIXMAP_SIZE = 16
local PIXMAP_CACHE = {}
local MENU_REVISION = 1

local ITEMS = {}
local SEEN_WINDOWS = {}
local SEEN_SNAPSHOT = nil
local BUS = nil
local BUS_ADDRESS = nil
local IFACE = nil
local MENU_IFACE = nil
local LOOP = nil
local DESKTOP = nil
local SCANS = 0

local function log(line)
  io.stderr:write("signal-de-background-tray: " .. tostring(line) .. "\n")
end

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function load_seen()
  local text = U.read(SEEN_FILE) or ""
  for key in text:gmatch("[^\r\n]+") do
    if key:match("^%d+:%d+$") then SEEN_WINDOWS[key] = true end
  end
  local keys = {}
  for key in pairs(SEEN_WINDOWS) do keys[#keys + 1] = key end
  table.sort(keys)
  SEEN_SNAPSHOT = table.concat(keys, "\n")
end

local function save_seen()
  local keys = {}
  for key in pairs(SEEN_WINDOWS) do keys[#keys + 1] = key end
  table.sort(keys)
  local snapshot = table.concat(keys, "\n")
  if snapshot == SEEN_SNAPSHOT then return end
  SEEN_SNAPSHOT = snapshot
  U.mkdir(S.CACHE .. "/ui")
  local tmp = SEEN_FILE .. ".tmp." .. tostring(own_pid())
  if U.write(tmp, snapshot .. (snapshot ~= "" and "\n" or "")) then
    if not os.rename(tmp, SEEN_FILE) then os.remove(tmp) end
  end
end

local function current_appearance()
  local ok, raw = pcall(function() return require("signal.theme").load_raw() end)
  if not ok or type(raw) ~= "table" then raw = {} end
  return TrayIcons.resolve_appearance(raw, U.read(S.THEME_AUTO) or "")
end

local function variant_dict(map)
  local entries = {}
  for name, value in pairs(map) do
    entries[#entries + 1] = GLib.Variant.new_dict_entry(
      GLib.Variant("s", name), GLib.Variant.new_variant(value))
  end
  return GLib.Variant.new_array(GLib.VariantType.new("{sv}"), entries)
end

local function empty_variant_array()
  return GLib.Variant.new_array(GLib.VariantType.new("v"), {})
end

local function empty_int_array()
  return GLib.Variant.new_array(GLib.VariantType.new("i"), {})
end

local function empty_string_array()
  return GLib.Variant.new_array(GLib.VariantType.new("s"), {})
end

local function encode_pixmap(path, size)
  local ok, pb = pcall(function()
    return GdkPixbuf.Pixbuf.new_from_file_at_scale(path, size, size, true)
  end)
  if not ok or not pb then return nil end
  local w = math.floor(tonumber(pb:get_width()) or 0)
  local h = math.floor(tonumber(pb:get_height()) or 0)
  local stride = math.floor(tonumber(pb:get_rowstride()) or 0)
  local channels = math.floor(tonumber(pb:get_n_channels()) or 0)
  if w <= 0 or h <= 0 or channels < 3 then return nil end
  local pixels = pb:get_pixels()
  local chunks = {}
  local n = 0
  for y = 0, h - 1 do
    local row = y * stride
    for x = 0, w - 1 do
      local i = row + x * channels + 1
      local r = pixels:byte(i) or 0
      local g = pixels:byte(i + 1) or 0
      local b = pixels:byte(i + 2) or 0
      local a = channels >= 4 and (pixels:byte(i + 3) or 0) or 255
      n = n + 1
      chunks[n] = string.char(a, r, g, b)
    end
  end
  local bytes = GLib.Bytes.new(table.concat(chunks))
  local ay = GLib.Variant.new_from_bytes(GLib.VariantType.new("ay"), bytes, false)
  return GLib.Variant.new_tuple({
    GLib.Variant("i", w), GLib.Variant("i", h), ay,
  })
end

local function icon_pixmaps(app, appearance)
  local key = tostring(appearance) .. "|" .. tostring(app.icon or "") ..
    "|" .. tostring(app.id or "") .. "|" .. tostring(app.name or "")
  local cached = PIXMAP_CACHE[key]
  if cached then return cached end
  local path = TrayIcons.resolve(app, appearance)
  if not path then return nil end
  local tuple = encode_pixmap(path, PIXMAP_SIZE)
  if not tuple then return nil end
  local arr = GLib.Variant.new_array(GLib.VariantType.new("(iiay)"), { tuple })
  PIXMAP_CACHE[key] = arr
  return arr
end

local function close_app(app)
  local processes = BA.list_processes()
  local pids = BA.descendant_pids(app and app.pids or {}, processes)
  if #pids == 0 then return false end
  local starts = {}
  for _, pid in ipairs(pids) do starts[pid] = BA.process_start(pid) end
  local cmd = BA.terminate_command(pids, "TERM")
  if not cmd then return false end
  local ok = U.run(cmd, { log = "/dev/null" })
  if not ok then return false end
  -- Make sure the app closes completely even if it ignores SIGTERM, while
  -- verifying the original process instance still owns each PID.
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1500, function()
    local alive = {}
    for _, pid in ipairs(pids) do
      local now = BA.process_start(pid)
      if now and now == starts[pid] then alive[#alive + 1] = pid end
    end
    if #alive > 0 then
      local kill_cmd = BA.terminate_command(alive, "KILL")
      if kill_cmd then U.run(kill_cmd, { log = "/dev/null" }) end
    end
    return false
  end)
  return true
end

local function existing_daemon()
  local pid = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if not pid or pid == own_pid() then return nil end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  local state = stat and stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return nil end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  if cmd:find("signal-de-background-tray", 1, true) then return pid end
  return nil
end

local function bus_address()
  local address = os.getenv("DBUS_SESSION_BUS_ADDRESS")
  if address and address ~= "" then return address end
  local ok, got = pcall(function()
    return Gio.dbus_address_get_for_bus_sync(Gio.BusType.SESSION, nil)
  end)
  if ok then return got end
  return nil
end

local function watcher_items()
  if not BUS then return {} end
  local ok, res = pcall(function()
    return BUS:call_sync("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
      "org.freedesktop.DBus.Properties", "Get",
      GLib.Variant("(ss)", {
        "org.kde.StatusNotifierWatcher", "RegisteredStatusNotifierItems",
      }), nil, Gio.DBusCallFlags.NONE, 800, nil)
  end)
  if not ok or not res then return {} end
  local ok_v, variant = pcall(function()
    return res:get_child_value(0):get_variant()
  end)
  if not ok_v or not variant then return {} end
  local out = {}
  local n = math.floor(tonumber(variant:n_children()) or 0)
  for i = 0, n - 1 do
    local oks, value = pcall(function()
      return variant:get_child_value(i):get_string()
    end)
    if oks and value and value ~= "" then out[#out + 1] = value end
  end
  return out
end

local function item_service_path(entry)
  local service, path = tostring(entry):match("^([^/]+)(/.*)$")
  if not service then return entry, "/StatusNotifierItem" end
  return service, path
end

local function existing_sni_info(own)
  local ids, pids = {}, {}
  for _, entry in ipairs(watcher_items()) do
    if not own[entry] then
      local service, path = item_service_path(entry)
      local ok, res = pcall(function()
        return BUS:call_sync(service, path, "org.freedesktop.DBus.Properties",
          "Get", GLib.Variant("(ss)", { "org.kde.StatusNotifierItem", "Id" }),
          nil, Gio.DBusCallFlags.NONE, 500, nil)
      end)
      if ok and res then
        local ok_s, id = pcall(function()
          return res:get_child_value(0):get_variant():get_string()
        end)
        if ok_s and id and id ~= "" then ids[#ids + 1] = id end
      end
      local ok_p, pid_res = pcall(function()
        return BUS:call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus",
          "org.freedesktop.DBus", "GetConnectionUnixProcessID",
          GLib.Variant("(s)", { service }), nil, Gio.DBusCallFlags.NONE, 500, nil)
      end)
      if ok_p and pid_res then
        local ok_pid, pid = pcall(function()
          return pid_res:get_child_value(0):get_uint32()
        end)
        if ok_pid and tonumber(pid) then pids[#pids + 1] = tonumber(pid) end
      end
    end
  end
  return ids, pids
end

local function register_with_watcher(conn)
  local ok, err = pcall(function()
    conn:call_sync("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
      "org.kde.StatusNotifierWatcher", "RegisterStatusNotifierItem",
      GLib.Variant("(s)", { "/StatusNotifierItem" }),
      nil, Gio.DBusCallFlags.NONE, 2000, nil)
  end)
  return ok, err
end

local function close_item(id)
  local item = ITEMS[id]
  if not item then return end
  ITEMS[id] = nil
  pcall(function() item.conn:close_sync(nil) end)
end

local function add_item(app, appearance)
  local conn, err = Gio.DBusConnection.new_for_address_sync(
    BUS_ADDRESS,
    Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
      Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
    nil, nil)
  if not conn then return nil, err end
  local id = app.id
  local item = { app = app, conn = conn, appearance = appearance }

  local function current_app()
    local cur = ITEMS[id]
    return cur and cur.app or app
  end

  local function on_method(_, _, _, _, method, _, invocation)
    pcall(function()
      if method == "Activate" or method == "SecondaryActivate" then
        local current = current_app()
        if current and current.id then Apps.launch_entry(current.id) end
      end
    end)
    pcall(function() invocation:return_value(nil) end)
  end

  local function current_pixmaps()
    local item_cur = ITEMS[id] or item
    return icon_pixmaps(current_app(), item_cur.appearance or "dark")
  end

  local function menu_label()
    local current = current_app()
    local desktop_id = tostring(current.id or ""):gsub("%.desktop$", "")
    local name = tostring(current.name or "")
    if name == "" then name = desktop_id end
    return "Quit " .. name
  end

  local function menu_props(menu_id)
    if menu_id == 0 then
      return variant_dict({
        ["children-display"] = GLib.Variant("s", "submenu"),
      })
    end
    return variant_dict({
      label = GLib.Variant("s", menu_label()),
      enabled = GLib.Variant("b", true),
      visible = GLib.Variant("b", true),
    })
  end

  local function menu_node(menu_id)
    if menu_id == 1 then
      return GLib.Variant.new_tuple({
        GLib.Variant("i", 1), menu_props(1), empty_variant_array(),
      })
    end
    local children = GLib.Variant.new_array(GLib.VariantType.new("v"), {
      GLib.Variant.new_variant(menu_node(1)),
    })
    return GLib.Variant.new_tuple({
      GLib.Variant("i", 0), menu_props(0), children,
    })
  end

  local function activate_menu_item(menu_id, event)
    if menu_id == 1 and event == "clicked" then
      local current = current_app()
      local ok, err = close_app(current)
      if not ok then log("could not close " .. tostring(current.id) .. ": " ..
        tostring(err or "no process")) end
    end
  end

  local function menu_event(params, index)
    local id = 0
    local event = ""
    pcall(function()
      id = tonumber(params:get_child_value(index):get_int32()) or 0
      event = tostring(params:get_child_value(index + 1):get_string())
    end)
    return id, event
  end

  local function on_menu_method(_, _, _, _, method, params, invocation)
    local ok, err = pcall(function()
      if method == "GetLayout" then
        local parent_id = 0
        pcall(function()
          parent_id = tonumber(params:get_child_value(0):get_int32()) or 0
        end)
        local layout = parent_id == 1 and menu_node(1) or menu_node(0)
        invocation:return_value(GLib.Variant.new_tuple({
          GLib.Variant("u", MENU_REVISION),
          layout,
        }))
      elseif method == "GetGroupProperties" then
        local ids = {}
        pcall(function()
          local values = params:get_child_value(0)
          local n = math.floor(tonumber(values:n_children()) or 0)
          for i = 0, n - 1 do
            local id = tonumber(values:get_child_value(i):get_int32())
            if id == 0 or id == 1 then ids[#ids + 1] = id end
          end
        end)
        if #ids == 0 then ids = { 0, 1 } end
        local entries = {}
        for _, id in ipairs(ids) do
          entries[#entries + 1] = GLib.Variant.new_tuple({
            GLib.Variant("i", id), menu_props(id),
          })
        end
        invocation:return_value(GLib.Variant.new_tuple({
          GLib.Variant.new_array(GLib.VariantType.new("(ia{sv})"), entries),
        }))
      elseif method == "GetProperty" then
        local id, name = 0, ""
        pcall(function()
          id = tonumber(params:get_child_value(0):get_int32()) or 0
          name = tostring(params:get_child_value(1):get_string())
        end)
        local prop
        if name == "children-display" and id == 0 then
          prop = GLib.Variant("s", "submenu")
        elseif name == "label" and id == 1 then
          prop = GLib.Variant("s", menu_label())
        elseif (name == "enabled" or name == "visible") and id == 1 then
          prop = GLib.Variant("b", true)
        else
          prop = GLib.Variant("s", "")
        end
        invocation:return_value(GLib.Variant.new_tuple({
          GLib.Variant.new_variant(prop),
        }))
      elseif method == "Event" then
        local id, event = menu_event(params, 0)
        activate_menu_item(id, event)
        invocation:return_value(nil)
      elseif method == "EventGroup" then
        pcall(function()
          local events = params:get_child_value(0)
          local n = math.floor(tonumber(events:n_children()) or 0)
          for i = 0, n - 1 do
            local event = events:get_child_value(i)
            local id = tonumber(event:get_child_value(0):get_int32()) or 0
            local name = tostring(event:get_child_value(1):get_string())
            activate_menu_item(id, name)
          end
        end)
        invocation:return_value(GLib.Variant.new_tuple({ empty_int_array() }))
      elseif method == "AboutToShow" then
        invocation:return_value(GLib.Variant.new_tuple({
          GLib.Variant("b", false),
        }))
      elseif method == "AboutToShowGroup" then
        invocation:return_value(GLib.Variant.new_tuple({
          empty_int_array(), empty_int_array(),
        }))
      else
        invocation:return_value(nil)
      end
    end)
    if not ok then
      log("menu method failed: " .. tostring(err))
      pcall(function()
        invocation:return_dbus_error("org.freedesktop.DBus.Error.Failed",
          tostring(err))
      end)
    end
  end

  local function on_menu_get(_, _, _, _, name)
    if name == "Version" then
      return GLib.Variant("u", 3)
    elseif name == "TextDirection" then
      return GLib.Variant("s", "ltr")
    elseif name == "Status" then
      return GLib.Variant("s", "normal")
    elseif name == "IconThemePath" then
      return empty_string_array()
    end
    error("unknown DBusMenu property " .. tostring(name))
  end

  local function on_get(_, _, _, _, name)
    local current = current_app()
    local desktop_id = tostring(current.id or ""):gsub("%.desktop$", "")
    if name == "Category" then
      return GLib.Variant("s", "ApplicationStatus")
    elseif name == "Id" then
      return GLib.Variant("s", desktop_id)
    elseif name == "Title" then
      return GLib.Variant("s", tostring(current.name or desktop_id) ..
        " — running in background; click to reopen")
    elseif name == "Status" then
      return GLib.Variant("s", "Active")
    elseif name == "WindowId" then
      return GLib.Variant("i", 0)
    elseif name == "IconName" then
      -- With a fixed monochrome pixmap, leave the icon name empty so the host
      -- uses the pixmap instead of resolving the dynamic palette theme.
      if current_pixmaps() then return GLib.Variant("s", "") end
      local icon = tostring(current.icon or "")
      if icon == "" or icon:sub(1, 1) == "/" then icon = desktop_id end
      return GLib.Variant("s", icon)
    elseif name == "IconPixmap" then
      local pixmaps = current_pixmaps()
      if not pixmaps then
        return GLib.Variant.new_array(GLib.VariantType.new("(iiay)"), {})
      end
      return pixmaps
    elseif name == "IconThemePath" then
      return GLib.Variant("s", ICON_THEME_PATH)
    elseif name == "ItemIsMenu" then
      return GLib.Variant("b", false)
    elseif name == "Menu" then
      return GLib.Variant("o", "/MenuBar")
    end
    error("unknown StatusNotifierItem property " .. tostring(name))
  end

  local method_cb, get_cb = Closure(on_method), Closure(on_get)
  local menu_method_cb, menu_get_cb = Closure(on_menu_method), Closure(on_menu_get)
  item.method_cb, item.get_cb = method_cb, get_cb
  item.menu_method_cb, item.menu_get_cb = menu_method_cb, menu_get_cb
  item.keepalive = {
    method_cb, get_cb, on_method, on_get,
    menu_method_cb, menu_get_cb, on_menu_method, on_menu_get,
  }
  conn:register_object("/StatusNotifierItem", IFACE, method_cb, get_cb, nil)
  conn:register_object("/MenuBar", MENU_IFACE, menu_method_cb, menu_get_cb, nil)

  local registered, reg_err = register_with_watcher(conn)
  if not registered then
    pcall(function() conn:close_sync(nil) end)
    return nil, reg_err
  end
  local ok_u, unique = pcall(function() return conn:get_unique_name() end)
  if not ok_u or not unique then unique = "" end
  item.entry = tostring(unique) .. "/StatusNotifierItem"
  return item
end

local function refresh()
  if not BUS_ADDRESS or not IFACE then return end
  if not DESKTOP or SCANS >= RELOAD_POLLS then
    if DESKTOP then Apps.refresh() end
    local ok_entries, entries = pcall(function() return Apps.visible_entries() end)
    if ok_entries and type(entries) == "table" then DESKTOP = entries end
    SCANS = 0
  end
  SCANS = SCANS + 1
  if not DESKTOP then return end

  local ok_list, scan = pcall(function()
    return BA.list({ entries = DESKTOP, with_windowed = true })
  end)
  if not ok_list or type(scan) ~= "table" or type(scan.background) ~= "table" then
    return
  end
  local appearance = current_appearance()

  local own = {}
  for _, item in pairs(ITEMS) do own[item.entry] = true end
  local listed = watcher_items()
  local listed_set = {}
  for _, entry in ipairs(listed) do listed_set[entry] = true end
  -- Re-register after a Waybar/watcher restart.
  for id, item in pairs(ITEMS) do
    if item.entry and not listed_set[item.entry] then
      local checked, res = pcall(function()
        return BUS:call_sync("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
          "org.freedesktop.DBus.Peer", "Ping", nil, nil,
          Gio.DBusCallFlags.NONE, 500, nil)
      end)
      if checked and res then register_with_watcher(item.conn) end
    end
  end
  -- Track process instances that have had a real window; freshly launched
  -- processes stay hidden until their first window appears. Once that process
  -- has no windows left but is still running, show its tray item.
  local live_keys = {}
  for _, app in ipairs(scan.windowed) do
    for _, pid in ipairs(app.pids or {}) do
      local key = BA.process_key(pid)
      if key then live_keys[key] = true end
    end
    BA.mark_windowed(SEEN_WINDOWS, app.pids)
  end
  for _, app in ipairs(scan.background) do
    for _, pid in ipairs(app.pids or {}) do
      local key = BA.process_key(pid)
      if key then live_keys[key] = true end
    end
  end
  for key in pairs(SEEN_WINDOWS) do
    if not live_keys[key] then SEEN_WINDOWS[key] = nil end
  end
  save_seen()
  local sni_ids, sni_pids = existing_sni_info(own)
  local apps = BA.filter_existing_sni(scan.background, sni_ids, sni_pids)
  apps = BA.filter_closed_windows(apps, SEEN_WINDOWS)

  local desired = {}
  for _, app in ipairs(apps) do desired[app.id] = app end
  local stale = {}
  for id in pairs(ITEMS) do
    if not desired[id] then stale[#stale + 1] = id end
  end
  for _, id in ipairs(stale) do close_item(id) end
  for id, app in pairs(desired) do
    local item = ITEMS[id]
    if item then
      local before = tostring(item.appearance or "dark") .. "|" ..
        tostring(item.app and item.app.icon or "")
      item.app = app
      item.appearance = appearance
      local after = tostring(item.appearance or "dark") .. "|" ..
        tostring(item.app and item.app.icon or "")
      if before ~= after then
        pcall(function()
          item.conn:emit_signal(nil, "/StatusNotifierItem",
            "org.kde.StatusNotifierItem", "NewIcon", GLib.Variant("()", {}))
        end)
      end
    else
      local added = add_item(app, appearance)
      if added then ITEMS[id] = added end
    end
  end
end

local function cleanup()
  for id in pairs(ITEMS) do close_item(id) end
  local pid = own_pid()
  local cur = tonumber((U.read(PID_FILE) or ""):match("^%s*(%d+)"))
  if cur == pid then os.remove(PID_FILE) end
end

function M.main(args)
  args = args or {}
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-background-tray [--list]")
      print("  Keeps windowless running apps as tray icons so clicking reopens them.")
      print("  --list prints detected background apps without starting the tray bridge.")
      return
    elseif a == "--list" then
      for _, app in ipairs(BA.list()) do
        print(app.id .. "\t" .. app.name .. "\t" .. tostring(app.icon or ""))
      end
      return
    end
  end
  if existing_daemon() then return end
  BUS = Gio.bus_get_sync(Gio.BusType.SESSION, nil)
  BUS_ADDRESS = bus_address()
  if not BUS or not BUS_ADDRESS then
    log("session bus unavailable")
    os.exit(1)
  end
  local node = Gio.DBusNodeInfo.new_for_xml(SNI_XML)
  IFACE = node.interfaces[1]
  local menu_node = Gio.DBusNodeInfo.new_for_xml(MENU_XML)
  MENU_IFACE = menu_node.interfaces[1]
  U.mkdir(S.CACHE .. "/ui")
  load_seen()
  U.write(PID_FILE, tostring(own_pid()) .. "\n")
  LOOP = GLib.MainLoop.new(nil, false)
  local function stop_signal()
    if LOOP then LOOP:quit() end
    return false
  end
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, stop_signal)
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 2, stop_signal)
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, function()
    local ok, err = pcall(refresh)
    if not ok then log("refresh failed: " .. tostring(err)) end
    return false
  end)
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, POLL_MS, function()
    local ok, err = pcall(refresh)
    if not ok then log("refresh failed: " .. tostring(err)) end
    return true
  end)
  LOOP:run()
  cleanup()
end

return M
