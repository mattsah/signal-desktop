-- One-way cleanup of legacy artifacts, including removed recommended apps.
local S = require("signal")
local U = require("signal.util")
local Sudo = require("signal.sudo")
local D = require("signal.deps")

local M = {}

-- Chord was a Meridian-toolkit recommended app; it was replaced by GNOME
-- Text Editor. Remove only the artifacts Signal installed for it.
local REMOVED_APP_FILES = {
  S.LOCAL_BIN .. "/chord",
  S.DATA_HOME .. "/applications/org.hexmoss.Chord.desktop",
  S.DATA_HOME .. "/icons/hicolor/scalable/apps/org.hexmoss.Chord.svg",
  S.DATA_HOME .. "/icons/hicolor/symbolic/apps/org.hexmoss.Chord-symbolic.svg",
  S.DATA_HOME .. "/metainfo/org.hexmoss.Chord.metainfo.xml",
  S.DATA_HOME .. "/locale/ru/chord.ftl",
  S.DATA_HOME .. "/locale/uk/chord.ftl",
}

local REMOVED_APP_DIRS = {
  S.CONFIG_HOME .. "/org.hexmoss.Chord",
  S.CACHE .. "/chord-target",
  S.CACHE .. "/recommended-src/chord",
}

local function remove_user_path(path, dry_run, log, removed)
  if not (U.exists(path) or U.is_link(path)) then return end
  if dry_run then
    log("would remove removed-app artifact: " .. path)
    return
  end
  local ok = U.run("rm -rf -- " .. U.shell_quote(path), { log = "/dev/null" })
  if ok then
    removed[#removed + 1] = path
  else
    log("could not remove removed-app artifact: " .. path)
  end
end

local function replace_chord_default(dry_run, log)
  local path = S.CONFIG_HOME .. "/mimeapps.list"
  local text = U.read(path)
  if not text or not text:find("org.hexmoss.Chord.desktop", 1, true) then return end
  if dry_run then
    log("would update Chord default in " .. path)
    return
  end
  local updated = text:gsub("org%.hexmoss%.Chord%.desktop", "org.gnome.TextEditor.desktop")
  if U.write(path, updated) then
    log("updated Chord default in " .. path)
  end
end

local OLD_COMMANDS = {
  "signal", "signal-autotheme", "signal-backdrop", "signal-bluetooth",
  "signal-calendar", "signal-check", "signal-icon-themes", "signal-idle",
  "signal-launch", "signal-lock", "signal-logout", "signal-media",
  "signal-menu", "signal-network", "signal-overview", "signal-power",
  "signal-reload", "signal-screenshot", "signal-settings", "signal-sudo-askpass",
  "signal-suspend", "signal-theme", "signal-update", "signal-wallpaper",
  "signal-wallpapers", "signal-waybar-fade", "signal-waybar-window",
  "signal-wifi", "signal-window", "signal-tray",
}

local function root_read(path)
  return U.read(path) or ""
end

function M.cleanup(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local removed = {}

  local function remove(path)
    if not (U.exists(path) or U.is_link(path)) then return end
    if dry_run then
      log("would remove legacy file: " .. path)
      return
    end
    local ok = U.run(Sudo.prefix() .. "rm -f -- " .. U.shell_quote(path),
      { log = "/dev/null" })
    if ok then
      removed[#removed + 1] = path
    else
      log("could not remove legacy file: " .. path)
    end
  end

  for _, name in ipairs(OLD_COMMANDS) do
    local path = "/usr/local/bin/" .. name
    if U.is_link(path) then
      local target = U.readlink(path) or ""
      if target:find(S.ROOT .. "/bin/", 1, true) == 1 then
        remove(path)
      end
    end
  end

  local greetd_config = root_read("/etc/greetd/config.toml")
  local greetd_niri = root_read("/etc/greetd/niri.kdl")
  local old_greetd = greetd_config:find("/usr/local/bin/niri ", 1, true) ~= nil
    or greetd_config:find("/usr/local/bin/regreet ", 1, true) ~= nil
    or greetd_niri:find("/usr/local/bin/regreet ", 1, true) ~= nil
    or greetd_niri:find("/usr/local/bin/niri ", 1, true) ~= nil

  if not old_greetd then
    if U.exists(D.NIRI_BIN) then
      remove("/usr/local/bin/niri")
      remove("/usr/local/bin/niri-session")
      if U.exists("/usr/lib/systemd/user/niri-sde.service") then
        remove("/usr/lib/systemd/user/niri.service")
        remove("/usr/lib/systemd/user/niri-shutdown.target")
      end
    end
    if U.exists(D.REGREET_BIN) then
      remove("/usr/local/bin/regreet")
    end
  end

  if U.exists(D.ALACRITTY_BIN) then
    remove("/usr/local/bin/alacritty")
    remove("/usr/share/applications/Alacritty.desktop")
    remove("/usr/share/icons/hicolor/scalable/apps/Alacritty.svg")
  end
  if U.exists("/usr/share/wayland-sessions/signal-de.desktop") then
    remove("/usr/share/wayland-sessions/signal.desktop")
  end

  if #removed > 0 then
    log("removed " .. #removed .. " legacy root artifact(s)")
  end

  local user_removed = {}
  for _, path in ipairs(REMOVED_APP_FILES) do
    remove_user_path(path, dry_run, log, user_removed)
  end
  for _, path in ipairs(REMOVED_APP_DIRS) do
    remove_user_path(path, dry_run, log, user_removed)
  end
  for _, name in ipairs({
    "appearance.toml", "fonts.toml", "themes.toml", "glass.toml",
    "surfaces.toml", "standalone-appearance.toml",
  }) do
    local path = S.CONFIG_HOME .. "/meridian/" .. name
    local text = U.read(path)
    if text and text:match("^# Generated by signal%-de%-theme") then
      remove_user_path(path, dry_run, log, user_removed)
    end
  end
  if not dry_run then
    pcall(function()
      if U.run("rmdir " .. U.shell_quote(S.CONFIG_HOME .. "/meridian") ..
          " 2>/dev/null", { log = "/dev/null" }) then
        user_removed[#user_removed + 1] = S.CONFIG_HOME .. "/meridian"
      end
    end)
  end
  if #user_removed > 0 then
    log("removed " .. #user_removed .. " removed-app artifact(s)")
  end
  replace_chord_default(dry_run, log)
  if not dry_run and #user_removed > 0 and U.which("update-desktop-database") then
    U.run("update-desktop-database " .. U.shell_quote(S.DATA_HOME .. "/applications") ..
      " >/dev/null 2>&1 || true", { log = "/dev/null" })
  end
  return true
end

return M
