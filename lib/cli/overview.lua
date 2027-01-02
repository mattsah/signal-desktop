-- `signal-de-overview`: grouped fuzzy search overlay across default apps,
-- applications, open windows and files. Uses a GTK3 layer-shell window so
-- groups, preferred apps and typography stay consistent with Signal.
local S = require("signal")
local U = require("signal.util")
local Apps = require("signal.apps")
local Win = require("signal.windows")
local UI = require("signal.ui")
local FileIndex = require("signal.file_index")
local PowerAction = require("signal.power_action")

local M = {}

local SKIP_APPS = {
  ["footclient.desktop"] = true,
  ["foot-server.desktop"] = true,
  ["org.gnome.Terminal.Preferences.desktop"] = true,
}

local trim = U.trim

local function url_decode(s)
  s = tostring(s or ""):gsub("&amp;", "&"):gsub("&lt;", "<"):gsub("&gt;", ">")
  s = s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
  return s
end

local function join_fields(...)
  local parts = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if v and v ~= "" then parts[#parts + 1] = tostring(v) end
  end
  return table.concat(parts, " "):lower()
end

local launch_detached = U.spawn_detached
local notify

-- ---------------------------------------------------------------------------
-- Providers
-- ---------------------------------------------------------------------------

local function preferred_roles()
  local by_id, by_role = {}, {}
  for _, role in ipairs(Apps.roles()) do
    local id = Apps.get(role.id)
    by_role[role.id] = id
    if id and id ~= "" then
      by_id[id] = by_id[id] or {}
      table.insert(by_id[id], role.label)
    end
  end
  return by_id, by_role
end

local ROLE_GLYPHS = {
  terminal = "\u{eb8e}", browser = "\u{e80b}", files = "\u{e2c7}",
  editor = "\u{e3c9}", markdown = "\u{e3c9}", mail = "\u{e0be}",
  images = "\u{e3f4}", video = "\u{e02c}", music = "\u{e405}",
}

local function default_apps_group(preferred, role_ids)
  local items = {}
  for _, role in ipairs(Apps.roles()) do
    local id = role_ids and role_ids[role.id] or Apps.get(role.id)
    local e = id and Apps.find(id) or nil
    local app_name = e and e.name or id or "Not installed"
    items[#items + 1] = {
      title = role.label,
      subtitle = app_name,
      icon = e and e.icon ~= "" and e.icon or nil,
      glyph = ROLE_GLYPHS[role.id] or "\u{e871}",
      action = { kind = "role", role = role.id },
      hay = join_fields(role.label, role.id, app_name, e and e.generic, e and e.keywords,
        e and e.comment, "default preferred app application"),
      priority = 60,
    }
  end
  return { id = "defaults", title = "Preferred Apps", items = items, limit = 12 }
end

local function run_command(cmd)
  launch_detached(cmd)
end

local function action_reopen(scope)
  return function()
    run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-overview") ..
      " --scope " .. U.shell_quote(scope))
  end
end

local ACTIONS = {
  {
    id = "reload", title = "Reload Signal",
    subtitle = "Re-render theme and reload desktop configs",
    keywords = "reload refresh theme configs signal",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-reload")) end,
  },
  {
    id = "settings", title = "Settings",
    subtitle = "Open Signal Settings",
    keywords = "settings preferences appearance config",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-settings")) end,
  },
  {
    id = "hotkeys", title = "Show Keybindings",
    subtitle = "Open the Niri hotkey overlay",
    keywords = "keybindings shortcuts hotkeys help",
    run = function() run_command("niri-sde msg action show-hotkey-overlay") end,
  },
  {
    id = "screenshot", title = "Screenshot Area",
    subtitle = "Capture a region to clipboard",
    keywords = "screenshot capture grim slurp area",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-screenshot")) end,
  },
  {
    id = "wallpapers", title = "Change Wallpaper",
    subtitle = "Open the floating wallpaper selector",
    keywords = "wallpaper background desktop picture selector",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-wallpapers")) end,
  },
  {
    id = "files-search", title = "Search Files",
    subtitle = "Open the launcher in Files scope",
    keywords = "files search find documents recent",
    run = action_reopen("files"),
  },
  {
    id = "window-search", title = "Window Search",
    subtitle = "Find and focus an open window",
    keywords = "window windows switch focus open",
    run = action_reopen("windows"),
  },
  {
    id = "lock", title = "Lock Screen",
    subtitle = "Lock the session",
    keywords = "lock screen idle gtklock",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-lock")) end,
  },
  {
    id = "wifi-networks", title = "Wi-Fi Networks",
    subtitle = "Choose a network, enter a password, or toggle Wi-Fi",
    keywords = "wifi wireless network connect networks password",
    run = function()
      run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-wifi"))
    end,
  },
  {
    id = "wifi", title = "Toggle Wi-Fi",
    subtitle = "Turn the Wi-Fi radio on or off",
    keywords = "wifi wireless network radio toggle",
    run = function()
      local nmcli = U.which("nmcli")
      if nmcli then
        U.run(U.shell_quote(nmcli) .. " radio wifi toggle 2>/dev/null", { log = "/dev/null" })
        notify("Wi-Fi toggled")
      else
        notify("nmcli unavailable")
      end
    end,
  },
  {
    id = "dnd", title = "Toggle Do Not Disturb",
    subtitle = "Silence desktop notifications",
    keywords = "notifications dnd mute silence mako",
    run = function()
      local makoctl = U.which("makoctl")
      if makoctl then
        U.run(U.shell_quote(makoctl) .. " mode -t do-not-disturb 2>/dev/null", { log = "/dev/null" })
      else
        notify("mako is not running")
      end
    end,
  },
  {
    id = "network-connections", title = "Network Settings",
    subtitle = "Manage saved connections, addresses, autoconnect and profiles",
    keywords = "network connections saved profiles ethernet vpn dns ip uuid address connect disconnect delete network-manager nmcli",
    run = function()
      run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
        " " .. U.shell_quote("network"))
    end,
  },
  {
    id = "bluetooth-settings", title = "Bluetooth Settings",
    subtitle = "Manage devices, pairing, trust, blocking and forgetting",
    keywords = "bluetooth settings devices pair connect disconnect trust block forget battery",
    run = function()
      run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
        " " .. U.shell_quote("bluetooth"))
    end,
  },
  {
    id = "bluetooth", title = "Bluetooth Devices",
    subtitle = "Pair, connect and manage Bluetooth devices",
    keywords = "bluetooth devices network settings pair trust block forget",
    run = function()
      run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-bluetooth"))
    end,
  },
  {
    id = "logout", title = "Log Out",
    subtitle = "Exit the Signal / Niri session",
    keywords = "logout quit exit session power",
    run = function()
      run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-logout"))
    end,
  },
  {
    id = "suspend", title = "Suspend",
    subtitle = "Lock the screen, then put the computer to sleep",
    keywords = "suspend sleep power",
    run = function() run_command(U.shell_quote(S.ROOT .. "/bin/signal-de-suspend")) end,
  },
  {
    id = "reboot", title = "Reboot",
    subtitle = "Restart the computer",
    keywords = "reboot restart power",
    run = function()
      local ok = PowerAction.run("reboot", function(line)
        io.stderr:write("signal-de-overview: " .. line .. "\n")
      end)
      if not ok then notify("Reboot failed") end
    end,
  },
  {
    id = "shutdown", title = "Shut Down",
    subtitle = "Power off the computer",
    keywords = "shutdown poweroff power",
    run = function()
      local ok = PowerAction.run("shutdown", function(line)
        io.stderr:write("signal-de-overview: " .. line .. "\n")
      end)
      if not ok then notify("Shut down failed") end
    end,
  },
}

local ACTION_BY_ID = {}
for _, action in ipairs(ACTIONS) do ACTION_BY_ID[action.id] = action end

local ACTION_GLYPHS = {
  reload = "\u{e5d5}", settings = "\u{e8b8}", hotkeys = "\u{e312}",
  screenshot = "\u{e412}", wallpapers = "\u{e1bc}", ["files-search"] = "\u{e2c7}",
  ["window-search"] = "\u{e069}", lock = "\u{e897}", ["wifi-networks"] = "\u{e63e}",
  wifi = "\u{e63e}", ["network-connections"] = "\u{e8be}",
  ["bluetooth-settings"] = "\u{e8bb}",
  bluetooth = "\u{e1a7}", dnd = "\u{e644}", logout = "\u{e9ba}",
  suspend = "\u{ef44}", reboot = "\u{f053}", shutdown = "\u{e8ac}",
}

local function actions_group()
  local items = {}
  for _, action in ipairs(ACTIONS) do
    items[#items + 1] = {
      title = action.title,
      subtitle = action.subtitle,
      glyph = ACTION_GLYPHS[action.id] or "\u{e8b8}",
      action = { kind = "action", id = action.id },
      hay = join_fields(action.title, action.subtitle, action.keywords),
      priority = 20,
    }
  end
  return { id = "actions", title = "Actions", items = items, limit = 20 }
end

local APP_CATEGORY_LABELS = {
  { "Player", "Media player" },
  { "WebBrowser", "Web browser" },
  { "FileManager", "File manager" },
  { "TextEditor", "Text editor" },
  { "TerminalEmulator", "Terminal" },
  { "Email", "Mail" },
  { "Development", "Development" },
  { "Game", "Game" },
  { "Office", "Office" },
  { "Graphics", "Graphics" },
  { "AudioVideo", "Audio & video" },
  { "Audio", "Audio" },
  { "Video", "Video" },
  { "Network", "Network" },
  { "Settings", "Settings" },
  { "System", "System" },
  { "Utility", "Utility" },
}

local function app_detail(e)
  if e.generic and e.generic ~= "" then return e.generic end
  if e.comment and e.comment ~= "" then return e.comment end
  if e.categories.Viewer and e.categories.Graphics then return "Image viewer" end
  for _, item in ipairs(APP_CATEGORY_LABELS) do
    if e.categories[item[1]] then return item[2] end
  end
  return nil
end

local function applications_group(preferred)
  local items = {}
  for _, e in ipairs(Apps.visible_entries()) do
    if not SKIP_APPS[e.id] and not e.id:match("^signal%-") then
      local roles = preferred[e.id]
      local badge = nil
      if roles and #roles > 0 then
        badge = "Preferred · " .. table.concat(roles, " / ")
      end
      items[#items + 1] = {
        title = e.name,
        subtitle = app_detail(e),
        badge = badge,
        icon = e.icon ~= "" and e.icon or nil,
        action = { kind = "app", id = e.id },
        hay = join_fields(e.name, e.generic, e.comment, e.keywords, e.exec, e.id,
          roles and table.concat(roles, " "), "app application"),
        priority = (roles and #roles > 0) and 120 or 0,
      }
    end
  end
  table.sort(items, function(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    local ta, tb = a.title:lower(), b.title:lower()
    if ta ~= tb then return ta < tb end
    return a.subtitle:lower() < b.subtitle:lower()
  end)
  return { id = "apps", title = "Applications", items = items, limit = 25 }
end

local function windows_group(focused_win)
  local items = {}
  local focused_id = focused_win and focused_win.id or nil
  local icon_by_app = {}
  for _, e in ipairs(Apps.visible_entries()) do
    local icon = e.icon ~= "" and e.icon or nil
    if icon then
      local base = e.id:lower():gsub("%.desktop$", "")
      icon_by_app[base] = icon
      if e.name and e.name ~= "" then icon_by_app[e.name:lower()] = icon end
    end
  end
  for _, w in ipairs(Win.list()) do
    local id, app, title = w.id, w.app_id or "", w.title or ""
    local name = trim(title)
    if name == "" then name = app ~= "" and app or ("Window " .. tostring(id)) end
    local is_focused = tonumber(id) == focused_id
    local app_key = app:lower():gsub("%.desktop$", "")
    local icon = icon_by_app[app_key]
    if not icon and app ~= "" then icon = app end
    items[#items + 1] = {
      title = name,
      subtitle = app ~= "" and app or nil,
      badge = is_focused and "Active" or nil,
      icon = icon,
      glyph = "\u{e069}",
      action = { kind = "window", id = tonumber(id) },
      hay = join_fields(name, app, "window windows open focus switch"),
      priority = is_focused and 10 or 0,
    }
  end
  table.sort(items, function(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    return a.title:lower() < b.title:lower()
  end)
  return { id = "windows", title = "Windows", items = items, limit = 25 }
end

local WINDOW_ACTIONS = {
  { id = "maximize", title = "Maximize window (100%)",
    subtitle = "Toggle full-width column", keywords = "maximize 100 full width column",
    run = Win.maximize },
  { id = "maximize-edges", title = "Maximize window to edges",
    subtitle = "Fill the screen without gaps or borders",
    keywords = "maximize edges monitor", run = Win.maximize_edges },
  { id = "float", title = "Toggle floating window",
    subtitle = "Float or tile the focused window",
    keywords = "float tile restore", run = Win.float },
  { id = "move-left", title = "Move window left",
    subtitle = "Set width 50% and move past the adjacent column",
    keywords = "move left column adjacent swap reorder", run = Win.move_left },
  { id = "move-right", title = "Move window right",
    subtitle = "Set width 50% and move past the adjacent column",
    keywords = "move right column adjacent swap reorder", run = Win.move_right },
  { id = "move-first", title = "Move window to left edge",
    subtitle = "Set width 50% and move to the far left",
    keywords = "move first left edge start", run = Win.move_first },
  { id = "move-last", title = "Move window to right edge",
    subtitle = "Set width 50% and move to the far right",
    keywords = "move last right edge end", run = Win.move_last },
  { id = "fullscreen", title = "Toggle fullscreen",
    subtitle = "Make the focused window fullscreen",
    keywords = "fullscreen", run = Win.fullscreen },
  { id = "close", title = "Close window",
    subtitle = "Close the focused window",
    keywords = "close quit", run = Win.close },
}

local WINDOW_ACTION_BY_ID = {}
for _, action in ipairs(WINDOW_ACTIONS) do WINDOW_ACTION_BY_ID[action.id] = action end

local WINDOW_ACTION_GLYPHS = {
  maximize = "\u{f1ce}", ["maximize-edges"] = "\u{e56b}", float = "\u{e911}",
  ["move-left"] = "\u{e5c4}", ["move-right"] = "\u{e5c8}",
  ["move-first"] = "\u{e5dc}", ["move-last"] = "\u{e5dd}",
  fullscreen = "\u{e5d0}", close = "\u{e5cd}",
}

local function window_actions_group(win)
  local items = {}
  if win then
    local focused = trim(win.title)
    if focused == "" then focused = win.app_id end
    for _, action in ipairs(WINDOW_ACTIONS) do
      items[#items + 1] = {
        title = action.title,
        subtitle = action.subtitle,
        glyph = WINDOW_ACTION_GLYPHS[action.id] or "\u{f1ce}",
        action = { kind = "window_action", id = action.id },
        hay = join_fields(action.title, action.subtitle, action.keywords,
          focused, win.app_id, "window actions focused"),
        priority = 30,
      }
    end
  end
  return { id = "window_actions", title = "Window Actions", items = items, limit = 12 }
end

local is_noisy_path = FileIndex.is_noisy_path

local function files_group(scope)
  local recent_cache, recent_map = nil, nil

  local function make_item(path, is_recent)
    path = tostring(path or ""):gsub("/+$", "")
    local rel = path
    if rel:sub(1, #S.HOME + 1) == S.HOME .. "/" then
      rel = "~/" .. rel:sub(#S.HOME + 2)
    end
    local base = path:match("([^/]+)$") or path
    return {
      title = base,
      subtitle = rel,
      badge = is_recent and "Recent" or nil,
      glyph = "\u{e873}",
      action = { kind = "file", path = path },
      hay = join_fields(base, rel, path, "file files search"),
      priority = is_recent and 15 or 0,
    }
  end

  local function load_recent()
    if recent_cache then return recent_cache end
    recent_cache, recent_map = {}, {}
    local recent = U.read(S.HOME .. "/.local/share/recently-used.xbel")
    if recent then
      local count = 0
      for href in recent:gmatch('href="([^"]+)"') do
        if href:sub(1, 7) == "file://" then
          local p = url_decode(href:sub(8))
          if not recent_map[p] and not is_noisy_path(p, false) and U.exists(p) then
            recent_map[p] = true
            recent_cache[#recent_cache + 1] = make_item(p, true)
            count = count + 1
            if count >= 60 then break end
          end
        end
      end
    end
    return recent_cache
  end

  local function fetch(raw_query)
    local query = (raw_query or ""):match("^%s*(.-)%s*$")
    load_recent()
    local items, seen = {}, {}
    local function add(item)
      local path = item.action.path
      if not seen[path] then
        seen[path] = true
        items[#items + 1] = item
      end
    end
    if query == "" then
      for _, item in ipairs(recent_cache) do add(item) end
      return items
    end
    for _, item in ipairs(recent_cache) do add(item) end
    for _, path in ipairs(FileIndex.search(query, 400)) do
      if #items >= 160 then break end
      if not seen[path] and U.exists(path) then
        add(make_item(path, recent_map[path] == true))
      end
    end
    return items
  end

  return {
    id = "files",
    title = "Files",
    fetch = fetch,
    hide_when_empty = (scope ~= "files"),
    limit = 25,
  }
end

local PLACEHOLDERS = {
  windows = "Search windows…",
  files = "Search files…",
  actions = "Search actions…",
  apps = "Search apps…",
}

function M.placeholder(scope)
  return PLACEHOLDERS[scope] or "Search apps, windows, files…"
end

function M.build_groups(scope)
  -- The apps module already validates its on-disk entries cache when loaded;
  -- clearing the in-process cache on every open forced an avoidable rescan.
  local preferred, role_ids = preferred_roles()
  local focused_win = Win.focused()
  local groups = {
    default_apps_group(preferred, role_ids),
    actions_group(),
    applications_group(preferred),
    windows_group(focused_win),
    window_actions_group(focused_win),
    files_group(scope),
  }
  if scope == "windows" then
    -- Window search is only a single window section; window actions stay in
    -- the full launcher instead of mixing into focused-window results.
    return { groups[4] }
  elseif scope == "files" then
    return { groups[6] }
  elseif scope == "actions" then
    return { groups[2] }
  elseif scope == "apps" then
    return { groups[1], groups[3] }
  end
  return groups
end

-- ---------------------------------------------------------------------------
-- Overlay lifecycle and actions
-- ---------------------------------------------------------------------------

local function close_overview()
  if os.getenv("NIRI_SOCKET") then
    U.run("niri-sde msg action close-overview", { log = "/dev/null" })
  end
end

notify = function(msg)
  local bin = U.which("notify-send")
  if bin then
    os.execute(U.shell_quote(bin) .. " 'Signal' " .. U.shell_quote(msg) .. " >/dev/null 2>&1 &")
  end
end

local function stop_running()
  UI.close("overview")
end

local function perform_action(action)
  if not action then return end
  if action.kind == "role" then
    local ok, err = Apps.launch(action.role)
    if not ok then notify("Could not launch: " .. tostring(err)) end
  elseif action.kind == "app" then
    local ok, err = Apps.launch_entry(action.id)
    if not ok then notify("Could not launch app: " .. tostring(err)) end
  elseif action.kind == "window" then
    U.run("niri-sde msg action focus-window --id " .. tostring(action.id), { log = "/dev/null" })
  elseif action.kind == "action" then
    local act = ACTION_BY_ID[action.id]
    if act and act.run then act.run() end
  elseif action.kind == "window_action" then
    local act = WINDOW_ACTION_BY_ID[action.id]
    if act and act.run then
      local ok, err = act.run()
      if not ok then notify("Window action failed: " .. tostring(err)) end
    end
  elseif action.kind == "file" then
    local opener = U.which("xdg-open") or U.which("gio")
    if opener then
      if opener:match("gio$") then
        launch_detached(U.shell_quote(opener) .. " open " .. U.shell_quote(action.path))
      else
        launch_detached(U.shell_quote(opener) .. " " .. U.shell_quote(action.path))
      end
    end
  end
end

local function run_overlay(initial_query, scope, query_file)
  UI.acquire("overview")

  if scope == nil or scope == "files" or scope == "all" then
    pcall(FileIndex.ensure_async)
  end

  -- Build every group before the layer surface is mapped so the first visible
  -- frame is already fully populated (no blank/pop-in flash).
  local groups = M.build_groups(scope)

  local ok_gui, gui = pcall(require, "overview.gui")
  if not ok_gui then
    UI.release("overview")
    close_overview()
    io.stderr:write("signal-de-overview: GTK search overlay unavailable: " .. tostring(gui) .. "\n")
    os.exit(1)
  end

  local ok, action = pcall(gui.run, {
    query = initial_query or "",
    query_file = query_file,
    placeholder = M.placeholder(scope),
    groups = groups,
  })
  local owned = UI.release("overview")
  if owned and query_file then os.remove(query_file) end
  if owned then close_overview() end
  if not ok then
    io.stderr:write("signal-de-overview: " .. tostring(action) .. "\n")
    os.exit(1)
  end
  perform_action(action)
end

function M.main(args)
  local query = ""
  local scope = nil
  local query_file = nil
  local i = 1
  local args = args or {}
  while i <= #args do
    local a = args[i]
    if a == "--close" then
      stop_running()
      return
    elseif a == "--query" then
      query = args[i + 1] or ""
      i = i + 1
    elseif a == "--query-file" then
      query_file = args[i + 1]
      i = i + 1
    elseif a == "--scope" then
      scope = args[i + 1]
      i = i + 1
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-overview [--query TEXT] [--query-file PATH] [--scope all|windows|files|actions|apps] [--close]")
      print("  Unified Signal launcher: actions, default apps, applications, windows and files.")
      return
    end
    i = i + 1
  end
  run_overlay(query, scope, query_file)
end

return M
