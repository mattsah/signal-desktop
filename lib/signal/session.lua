-- GDM session registration, portal preferences and config/command symlinks.
local S = require("signal")
local U = require("signal.util")
local Features = require("signal.features")
local Sudo = require("signal.sudo")
local Config = require("signal.config_layout")

local M = {}

M.SESSION_FILE = "/usr/share/wayland-sessions/signal-de.desktop"
M.PORTAL_FILE = "/usr/share/xdg-desktop-portal/niri-portals.conf"
M.UDEV_BACKLIGHT = "/etc/udev/rules.d/90-signal-backlight.rules"
M.NIRI_SESSION = "/usr/local/bin/niri-session-sde"
M.COMMANDS = {
  "signal-de", "signal-de-theme", "signal-de-reload", "signal-de-wallpaper",
  "signal-de-autotheme", "signal-de-settings", "signal-de-overview",
  "signal-de-file-index",
  "signal-de-wallpapers", "signal-de-file-picker", "signal-de-backdrop", "signal-de-waybar-fade",
  "signal-de-media", "signal-de-wifi", "signal-de-network", "signal-de-bluetooth",
  "signal-de-power", "signal-de-quick", "signal-de-battery", "signal-de-calendar",
  "signal-de-notifications",
  "signal-de-menu", "signal-de-launch",
  "signal-de-window", "signal-de-logout", "signal-de-lock", "signal-de-suspend",
  "signal-de-idle", "signal-de-screen", "signal-de-check", "signal-de-screenshot",
  "signal-de-icon-themes", "signal-de-waybar-window",
  "signal-de-waybar-bluetooth", "signal-de-waybar-battery",
  "signal-de-open-url", "signal-de-test", "signal-de-update",
  "signal-de-display-watch",
}

local function session_desktop()
  -- Prefer niri-session so niri runs as a systemd user service and activates
  -- graphical-session.target (required by xdg-desktop-portal-gnome).
  local exec = U.exists(M.NIRI_SESSION) and M.NIRI_SESSION or "/usr/local/bin/niri-sde --session"
  return string.format([[[Desktop Entry]
Name=Signal DE (Niri)
Comment=Signal DE custom desktop environment on the Niri compositor
Exec=%s
TryExec=/usr/local/bin/niri-sde
Type=Application
DesktopNames=niri
]], exec)
end

local function ensure_showtime_resize_shim(log, dry_run)
  local lib_dir = S.HOME .. "/.local/lib/signal-de"
  local lib = lib_dir .. "/showtime-no-resize.so"
  local src = S.ROOT .. "/config/showtime/no-resize.c"
  if dry_run then
    log("would build Showtime resize shim -> " .. lib)
    return true
  end
  U.mkdir(lib_dir)
  local gcc = U.which("gcc")
  local pkg = U.which("pkg-config")
  local ok = false
  if gcc and pkg then
    local tmp = lib .. ".tmp." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000))
    os.remove(tmp)
    local flags = " $(env -u LD_PRELOAD pkg-config --cflags --libs glib-2.0 gobject-2.0 2>/dev/null)"
    ok = U.run("env -u LD_PRELOAD " .. U.shell_quote(gcc) ..
      " -shared -fPIC -o " .. U.shell_quote(tmp) ..
      " " .. U.shell_quote(src) .. flags .. " -ldl",
      { log = S.LOGS .. "/showtime-shim-build.log" })
    if ok and U.exists(tmp) then
      ok = os.rename(tmp, lib) ~= nil
      if not ok then os.remove(tmp) end
    else
      os.remove(tmp)
      ok = false
    end
    if ok then
      log("built Showtime resize shim: " .. lib)
    else
      log("warning: could not build Showtime resize shim (see showtime-shim-build.log)")
    end
  end
  return ok
end

local function ensure_showtime_launcher(log, dry_run)
  local target = S.LOCAL_BIN .. "/showtime"
  local src = S.ROOT .. "/bin/signal-de-showtime"
  if U.is_link(target) then
    if U.readlink(target) == src then return true end
    log("leaving existing showtime launcher untouched: " .. target)
    return true
  elseif U.exists(target) then
    log("leaving existing showtime launcher untouched: " .. target)
    return true
  end
  return U.ensure_link(target, src, dry_run, log)
end

-- GNOME's Showtime desktop entry runs `/usr/bin/showtime` directly (bypassing
-- PATH), so file opens from the launcher/Files skip the resize shim. Install
-- a user desktop override that invokes the Signal wrapper instead.
local SHOWTIME_DESKTOP = S.DATA_HOME .. "/applications/org.gnome.Showtime.desktop"

local function ensure_showtime_desktop(log, dry_run)
  local src = S.ROOT .. "/config/applications/org.gnome.Showtime.desktop"
  if not U.exists(src) then return true end
  local current = U.read(SHOWTIME_DESKTOP)
  if current ~= nil then
    local stock = current:find("Exec=showtime ", 1, true) ~= nil
    if not stock then
      log("leaving existing Showtime desktop entry untouched: " .. SHOWTIME_DESKTOP)
      return true
    end
  end
  if dry_run then
    log("would install Showtime desktop override " .. SHOWTIME_DESKTOP)
    return true
  end
  local launcher = S.LOCAL_BIN .. "/showtime"
  local text = assert(U.read(src))
  text = text:gsub("Exec=showtime", "Exec=" .. launcher)
  U.mkdir(S.DATA_HOME .. "/applications")
  local ok, err = U.write(SHOWTIME_DESKTOP, text)
  if not ok then return false, err or "could not write " .. SHOWTIME_DESKTOP end
  log("installed Showtime desktop override: " .. SHOWTIME_DESKTOP)
  if U.which("update-desktop-database") then
    U.run("update-desktop-database " .. U.shell_quote(S.DATA_HOME .. "/applications") ..
      " >/dev/null 2>&1 || true", { log = "/dev/null" })
  end
  return true
end

local function ensure_waybar_center_tooltips(log, dry_run)
  local lib_dir = S.HOME .. "/.local/lib/signal-de"
  local lib = lib_dir .. "/waybar-center-tooltip.so"
  local src = S.ROOT .. "/config/waybar/center-tooltip.c"
  local drop_in_dir = S.CONFIG_HOME .. "/systemd/user/waybar.service.d"
  local drop_in = drop_in_dir .. "/signal-de.conf"
  local legacy_drop_in = drop_in_dir .. "/10-signal-center-tooltip.conf"
  if dry_run then
    log("would build Waybar center-tooltip LD_PRELOAD shim -> " .. lib)
    log("would configure waybar.service drop-in -> " .. drop_in)
    return true
  end
  U.mkdir(lib_dir)
  local gcc = U.which("gcc")
  local pkg = U.which("pkg-config")
  local ok = false
  if gcc and pkg then
    -- Build to a temporary path and atomically replace the installed shim.
    -- The install process (and Waybar) may already have LD_PRELOAD pointing
    -- at `lib`; truncating it in place during gcc made child processes fail
    -- with "file too short".
    local tmp = lib .. ".tmp." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000))
    os.remove(tmp)
    local flags = " $(env -u LD_PRELOAD pkg-config --cflags --libs gtk+-3.0 2>/dev/null)"
    ok = U.run("env -u LD_PRELOAD " .. U.shell_quote(gcc) ..
      " -shared -fPIC -o " .. U.shell_quote(tmp) ..
      " " .. U.shell_quote(src) .. flags .. " -ldl",
      { log = S.LOGS .. "/waybar-tooltip-build.log" })
    if ok and U.exists(tmp) then
      local renamed = os.rename(tmp, lib)
      ok = renamed ~= nil
      if not ok then os.remove(tmp) end
    else
      os.remove(tmp)
      ok = false
    end
    if ok then log("built Waybar center-tooltip shim: " .. lib)
    else log("warning: could not build Waybar center-tooltip shim (see waybar-tooltip-build.log)") end
  end
  if ok and U.exists(lib) then
    U.mkdir(drop_in_dir)
    if U.exists(legacy_drop_in) then os.remove(legacy_drop_in) end
    -- Start the portal before Waybar so Waybar's appearance query and GTK
    -- color-scheme reads never race D-Bus activation at login. The portal unit
    -- itself starts its GTK/GNOME backends directly first, avoiding stale
    -- teardown-time D-Bus activation stalls across logout/login.
    local content = "[Unit]\nWants=xdg-desktop-portal.service\n" ..
      "After=xdg-desktop-portal.service\n\n" ..
      "[Service]\nEnvironment=LD_PRELOAD=" .. lib ..
      "\nEnvironment=SIGNAL_TOOLTIP_MARGIN=36" ..
      "\nEnvironment=SIGNAL_TOOLTIP_DELAY_MS=3000\n"
    if U.read(drop_in) ~= content then
      assert(U.write(drop_in, content))
      log("configured waybar.service center-tooltip drop-in")
    end
  end
  return true
end

local function ensure_kitty_theme(log, dry_run)
  local dir = S.CONFIG_HOME .. "/kitty"
  local theme_file = dir .. "/signal-de-theme.conf"
  local conf = dir .. "/kitty.conf"
  if not Features.available("kitty") then
    log("kitty not installed; skipping kitty theme config")
    return true
  end
  if dry_run then
    log("would ensure " .. theme_file .. " is generated")
    log("would ensure kitty.conf includes signal-de-theme.conf")
    return true
  end
  U.mkdir(dir)
  local text = U.read(conf)
  local has_include = false
  if text then
    for line in (text .. "\n"):gmatch("(.-)\n") do
      local trimmed = line:match("^%s*(.-)%s*$")
      if trimmed:match("^include%s+.*signal%-de%-theme%.conf$") then
        has_include = true
        break
      end
    end
  end
  if not text then
    U.write(conf, "# Signal Desktop theme; add your own kitty settings below.\n" ..
      "include signal-de-theme.conf\n")
    log("created kitty config: " .. conf)
  elseif not has_include then
    local sep = text == "" and "" or (text:sub(-1) == "\n" and "" or "\n")
    U.write(conf, text .. sep ..
      "# Signal Desktop theme (edit via Signal Settings)\n" ..
      "include signal-de-theme.conf\n")
    log("added Signal kitty theme include to " .. conf)
  end
  return true
end

function M.owned_paths()
  local files, dirs = {}, {}
  local seen = {}
  local function add_file(path)
    if not path or seen[path] then return end
    if U.exists(path) or U.is_link(path) then
      seen[path] = true
      files[#files + 1] = path
    end
  end
  local function add_dir(path)
    if not path or seen[path] then return end
    if U.exists(path) then
      seen[path] = true
      dirs[#dirs + 1] = path
    end
  end
  local function add_command(name)
    local short = name == "signal-de" and "sde" or
      name:gsub("^signal%-de%-", "sde-")
    add_file(S.LOCAL_BIN .. "/" .. name)
    add_file("/usr/local/bin/" .. name)
    if short ~= name then
      add_file(S.LOCAL_BIN .. "/" .. short)
      add_file("/usr/local/bin/" .. short)
    end
  end
  for _, path in ipairs({
    M.SESSION_FILE, M.PORTAL_FILE, M.UDEV_BACKLIGHT,
    "/etc/greetd/config.toml", "/etc/greetd/regreet.toml",
    "/etc/greetd/regreet.css", "/etc/greetd/niri.kdl",
    "/etc/greetd/gtkgreet.css",
    S.HOME .. "/.xinputrc",
    S.CONFIG_HOME .. "/autostart/blueman.desktop",
    S.HOME .. "/.local/share/applications/blueman-manager.desktop",
    S.HOME .. "/.local/share/applications/blueman-adapters.desktop",
    S.CONFIG_HOME .. "/GIMP/3.0/gimp.css",
    S.CONFIG_HOME .. "/pipewire/pipewire-pulse.conf.d/51-signal-switch-on-connect.conf",
    S.CONFIG_HOME .. "/wireplumber/wireplumber.conf.d/51-signal-bluetooth.conf",
    S.CONFIG_HOME .. "/xdg-desktop-portal/niri-portals.conf",
    S.CONFIG_HOME .. "/systemd/user/xdg-desktop-portal.service.d/signal-de.conf",
    S.CONFIG_HOME .. "/systemd/user/xdg-desktop-portal-gtk.service.d/signal-de.conf",
    S.CONFIG_HOME .. "/systemd/user/signal-de-idle.service",
    S.CONFIG_HOME .. "/systemd/user/graphical-session.target.wants/signal-de-idle.service",
    S.HOME .. "/.local/share/applications/niri-mimeapps.list",
    S.HOME .. "/.local/share/applications/signal-de-settings.desktop",
    S.HOME .. "/.local/share/applications/signal-de-wallpapers.desktop",
    S.CONFIG_HOME .. "/environment.d/20-signal-de-path.conf",
    S.DATA_HOME .. "/applications/org.gnome.Showtime.desktop",
    S.HOME .. "/.local/lib/signal-de/waybar-center-tooltip.so",
    S.HOME .. "/.local/lib/signal-de/showtime-no-resize.so",
    S.LOCAL_BIN .. "/showtime",
    S.CONFIG_HOME .. "/systemd/user/waybar.service.d/signal-de.conf",
  }) do add_file(path) end
  for _, cmd in ipairs(M.COMMANDS) do add_command(cmd) end
  add_dir("/usr/share/themes/Signal-Dark")
  add_dir("/usr/share/themes/Signal-Light")
  add_dir(S.HOME .. "/.local/lib/signal-de")
  table.sort(files)
  table.sort(dirs)
  return files, dirs
end

function M.install(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true

  if dry_run then
    log("would register Signal session: " .. M.SESSION_FILE)
    log("would install portal config: " .. M.PORTAL_FILE)
  else
    local tmp = S.CACHE .. "/signal-de.desktop"
    U.mkdir(S.CACHE)
    assert(U.write(tmp, session_desktop()))
    local SU = Sudo.prefix()
    local ok, _, out = U.run(SU .. "install -m 0644 " .. U.shell_quote(tmp) .. " " .. U.shell_quote(M.SESSION_FILE),
                             { log = "/dev/null" })
    if not ok then return false, "Signal session install failed: " .. U.truncate(out, 300) end
    log("registered Signal session: " .. M.SESSION_FILE)

    ok, _, out = U.run(SU .. "install -Dm0644 " .. U.shell_quote(S.ROOT .. "/config/xdg-desktop-portal/niri-portals.conf") ..
                       " " .. U.shell_quote(M.PORTAL_FILE), { log = "/dev/null" })
    if not ok then return false, "portal config install failed: " .. U.truncate(out, 300) end
    log("installed portal config: " .. M.PORTAL_FILE)

    ok, _, out = U.run(SU .. "install -Dm0644 " .. U.shell_quote(S.ROOT .. "/config/udev/90-signal-backlight.rules") ..
                       " " .. U.shell_quote(M.UDEV_BACKLIGHT) .. " && " .. SU ..
                       "udevadm control --reload-rules && " .. SU ..
                       "udevadm trigger --subsystem-match=backlight", { log = "/dev/null" })
    if not ok then return false, "backlight udev rule install failed: " .. U.truncate(out, 300) end
    log("installed backlight udev rule: " .. M.UDEV_BACKLIGHT)
  end

  Config.ensure(log, dry_run)
  ensure_kitty_theme(log, dry_run)
  -- Avoid IBus autostart notification/env hooks by default (no IM daemon needed
  -- for plain keyboard input), and suppress any leftover Blueman tray applet
  -- and desktop entries (Signal's own Bluetooth UI replaces Blueman entirely;
  -- BlueZ/bluetoothctl is the only backend).
  U.ensure_link(S.HOME .. "/.xinputrc", S.ROOT .. "/config/im-config/xinputrc", dry_run, log)
  U.ensure_link(S.CONFIG_HOME .. "/autostart/blueman.desktop",
                S.ROOT .. "/config/autostart/blueman.desktop", dry_run, log)
  U.ensure_link(S.HOME .. "/.local/share/applications/blueman-manager.desktop",
                S.ROOT .. "/config/applications/blueman-manager.desktop", dry_run, log)
  U.ensure_link(S.HOME .. "/.local/share/applications/blueman-adapters.desktop",
                S.ROOT .. "/config/applications/blueman-adapters.desktop", dry_run, log)
  -- Configure ReGreet when it is selected in Recommended applications; never
  -- remove packages or overwrite an unselected login-manager setup.
  if require("signal.recommended_apps").is_selected("regreet") then
    local ok_lm, err_lm = require("signal.login_manager").install(log, {
      dry_run = dry_run,
    })
    if not ok_lm then return false, err_lm end
  else
    log("ReGreet not selected; leaving login manager unchanged")
  end
  -- GTK settings.ini links (fonts/prefer-dark); palette lives in the
  -- Signal-Dark / Signal-Light GTK3 themes so running GTK3 apps update live
  -- via gsettings gtk-theme. GTK4/libadwaita follows color-scheme live.
  for _, dir in ipairs({ "gtk-3.0", "gtk-4.0" }) do
    local legacy = S.CONFIG_HOME .. "/" .. dir .. "/gtk.css"
    local legacy_target = S.ROOT .. "/config/gtk/" .. dir .. "/gtk.css"
    if not dry_run and U.is_link(legacy) and U.readlink(legacy) == legacy_target then
      os.remove(legacy)
      log("removed legacy GTK user css: " .. legacy)
    end
  end
  for _, name in ipairs({ "Signal-Dark", "Signal-Light" }) do
    local target = S.THEMES_DIR .. "/" .. name
    local link = "/usr/share/themes/" .. name
    if dry_run then
      log("would install system GTK theme: " .. link)
    elseif U.exists(target) then
      local SU = Sudo.prefix()
      local ok_t = U.run(SU .. "rm -rf " .. U.shell_quote(link) .. " && " ..
        SU .. "mkdir -p /usr/share/themes && " ..
        SU .. "cp -a " .. U.shell_quote(target) .. " " .. U.shell_quote(link),
        { log = "/dev/null" })
      if not ok_t then return false, "could not install system GTK theme " .. link end
      log("installed system GTK theme: " .. link)
    end
  end
  -- GIMP (when installed) runs its System theme; this user stylesheet adds
  -- Signal dock-tab spacing on top of GIMP's zero-padding system CSS.
  if Features.available("gimp") then
    U.ensure_link(S.CONFIG_HOME .. "/GIMP/3.0/gimp.css",
                  S.USER_CONFIG .. "/gimp.css", dry_run, log)
  end
  ensure_waybar_center_tooltips(log, dry_run)
  ensure_showtime_resize_shim(log, dry_run)
  ensure_showtime_launcher(log, dry_run)
  ensure_showtime_desktop(log, dry_run)
  -- Switch default output to newly connected audio devices (Bluetooth
  -- headsets) via PipeWire's PulseAudio module.
  U.ensure_link(S.CONFIG_HOME .. "/pipewire/pipewire-pulse.conf.d/51-signal-switch-on-connect.conf",
                S.ROOT .. "/config/pipewire/pipewire-pulse.conf.d/51-signal-switch-on-connect.conf",
                dry_run, log)
  -- Keep idle A2DP transports open; some headsets disconnect or fail to resume
  -- when WirePlumber suspends the sink after a few seconds of silence.
  U.ensure_link(S.CONFIG_HOME .. "/wireplumber/wireplumber.conf.d/51-signal-bluetooth.conf",
                S.ROOT .. "/config/wireplumber/wireplumber.conf.d/51-signal-bluetooth.conf",
                dry_run, log)
  -- Per-user portal preference: takes precedence over /usr/share and works
  -- immediately, without waiting for a privileged re-install.
  U.ensure_link(S.CONFIG_HOME .. "/xdg-desktop-portal/niri-portals.conf",
                S.ROOT .. "/config/xdg-desktop-portal/niri-portals.conf", dry_run, log)
  -- Portal drop-ins: only start portals inside an active graphical session,
  -- so teardown-time activation cannot leave a stuck portal for the next login.
  local portal_units = { "xdg-desktop-portal.service", "xdg-desktop-portal-gtk.service" }
  for _, unit in ipairs(portal_units) do
    local drop = S.CONFIG_HOME .. "/systemd/user/" .. unit .. ".d"
    U.ensure_link(drop .. "/signal-de.conf",
                  S.ROOT .. "/config/systemd/user/" .. unit .. ".d/signal-de.conf",
                  dry_run, log)
    local legacy = drop .. "/10-after-session.conf"
    if not dry_run and U.is_link(legacy) then
      os.remove(legacy)
      log("removed legacy portal drop-in: " .. legacy)
    end
  end
  -- Idle lock/suspend helper starts with the graphical session.
  U.ensure_link(S.CONFIG_HOME .. "/systemd/user/signal-de-idle.service",
                S.ROOT .. "/config/systemd/user/signal-de-idle.service", dry_run, log)
  U.ensure_link(S.CONFIG_HOME .. "/systemd/user/graphical-session.target.wants/signal-de-idle.service",
                "../signal-de-idle.service", dry_run, log)
  if not dry_run then
    local old_override = S.CONFIG_HOME .. "/systemd/user/xdg-desktop-portal-gnome.service"
    local old_target = S.ROOT .. "/config/systemd/user/xdg-desktop-portal-gnome.service"
    if U.is_link(old_override) and U.readlink(old_override) == old_target then
      os.remove(old_override)
      log("removed obsolete portal override: " .. old_override)
    end
    U.run("systemctl --user daemon-reload", { log = "/dev/null" })
  end

  U.mkdir(S.LOCAL_BIN)
  local function ensure_command_link(name, src)
    U.ensure_link(S.LOCAL_BIN .. "/" .. name, src, dry_run, log)
    local target = "/usr/local/bin/" .. name
    if dry_run then
      log("would link " .. target .. " -> " .. src)
    elseif U.is_link(target) and U.readlink(target) == src then
      -- already correct
    else
      local ok, _, out = U.run(Sudo.prefix() .. "ln -sfn " .. U.shell_quote(src) .. " " .. U.shell_quote(target),
                               { log = "/dev/null" })
      if not ok then return false, "linking " .. target .. " failed: " .. U.truncate(out, 300) end
      log("linked " .. target .. " -> " .. src)
    end
  end
  for _, cmd in ipairs(M.COMMANDS) do
    local src = S.ROOT .. "/bin/" .. cmd
    ensure_command_link(cmd, src)
    local short = cmd == "signal-de" and "sde" or cmd:gsub("^signal%-de%-", "sde-")
    if short ~= cmd then ensure_command_link(short, src) end
  end

  local gnome_mime = "/usr/share/applications/gnome-mimeapps.list"
  local niri_mime = S.HOME .. "/.local/share/applications/niri-mimeapps.list"
  if U.is_link(niri_mime) and not U.exists(niri_mime) then
    if dry_run then
      log("would remove stale broken MIME association link: " .. niri_mime)
    else
      os.remove(niri_mime)
      log("removed stale broken MIME association link: " .. niri_mime)
    end
  elseif U.exists(gnome_mime) and not U.exists(niri_mime) and not U.is_link(niri_mime) then
    U.ensure_link(niri_mime, gnome_mime, dry_run, log)
  end

  -- Application entries so Signal apps appear in the launcher/overview search.
  U.ensure_link(S.HOME .. "/.local/share/applications/signal-de-settings.desktop",
                S.ROOT .. "/config/applications/signal-de-settings.desktop", dry_run, log)
  U.ensure_link(S.HOME .. "/.local/share/applications/signal-de-wallpapers.desktop",
                S.ROOT .. "/config/applications/signal-de-wallpapers.desktop", dry_run, log)

  -- Hidden wallpaper library directory (explicit manifest, no auto scanning).
  local wallpaper_dir = S.CACHE .. "/wallpaper-library"
  if not dry_run then
    U.mkdir(wallpaper_dir)
  else
    log("would ensure wallpaper library: " .. wallpaper_dir)
  end

  -- Starship/shell prompt integration follows the selected prompt style.
  pcall(function()
    require("signal.shell_prompt").sync(log, { dry_run = dry_run })
  end)
  -- PATH/session environment shared by shells and systemd user services.
  pcall(function()
    require("signal.shell_prompt").sync_environment(log, { dry_run = dry_run })
  end)

  -- Browser integration (optional installer choice): Firefox-family theme,
  -- Media Session/MPRIS media controls, and common Chromium-family browsers
  -- (which expose MPRIS by default on Linux).
  if opts.browser_integration == false then
    log("browser integration skipped")
  else
    require("signal.firefox").sync(dry_run, log)
    local found = {}
    for _, bin in ipairs({ "chromium", "chromium-browser", "google-chrome",
                           "google-chrome-stable", "brave-browser", "brave",
                           "vivaldi-stable", "vivaldi", "opera",
                           "microsoft-edge", "microsoft-edge-stable" }) do
      if U.which(bin) then found[#found + 1] = bin end
    end
    if #found > 0 then
      log("Chromium-family browser detected (" .. table.concat(found, ", ") ..
        "); uses native Linux MPRIS/Media Session media controls and GTK/system dark mode (no extension required)")
    else
      log("Chromium-family browser detected: none")
    end
  end

  -- If OpenCode is installed, make its TUI follow the system/terminal theme.
  if Features.available("opencode") then
    local cfg_dir = S.CONFIG_HOME .. "/opencode"
    local cfg = cfg_dir .. "/opencode.json"
    if dry_run then
      log("would set opencode theme=system in " .. cfg)
    else
      U.mkdir(cfg_dir)
      if U.exists(cfg) and U.which("jq") then
        local tmp = cfg .. ".tmp"
        local ok = U.run("jq '.theme = \"system\"' " .. U.shell_quote(cfg) ..
                         " > " .. U.shell_quote(tmp) .. " && mv " .. U.shell_quote(tmp) .. " " ..
                         U.shell_quote(cfg), { log = "/dev/null" })
        if ok then log("configured opencode theme: system") end
      elseif not U.exists(cfg) then
        local ok = U.write(cfg, '{\n  "$schema": "https://opencode.ai/config.json",\n  "theme": "system"\n}\n')
        if ok then log("configured opencode theme: system") end
      end
    end
  end

  if not dry_run then
    pcall(function()
      local files, dirs = M.owned_paths()
      require("signal.installed").record("session", {
        kind = "session",
        name = "Session and links",
        version = S.VERSION,
        files = files,
        dirs = dirs,
      })
    end)
    pcall(function() require("signal.build_info").record() end)
  end
  pcall(function()
    require("signal.legacy").cleanup(log, { dry_run = dry_run })
  end)
  pcall(function()
    require("signal.installed").reconcile(log, { dry_run = dry_run })
  end)

  return true
end

return M
