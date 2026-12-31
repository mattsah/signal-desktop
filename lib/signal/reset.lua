-- `./signal reset`: reset user settings, wallpapers and asset caches to a fresh
-- install state, keeping the installed system and compiled sources/builds.
local S = require("signal")
local U = require("signal.util")

local M = {}

local function rm(path, dry, log, is_dir)
  if not (U.exists(path) or U.is_link(path)) then return false end
  if dry then
    log((is_dir and "would remove directory: " or "would remove file: ") .. path)
    return true
  end
  local ok = U.run("rm " .. (is_dir and "-rf " or "-f ") .. "-- " ..
    U.shell_quote(path), { log = "/dev/null" })
  if not ok then log("could not remove " .. path) end
  return ok
end

-- Cached build/source/session entries that reset keeps (compiled components
-- and the Wallz collection), so a reset never rebuilds the toolchain.
local KEEP_CACHE = {
  ["logs"] = true,
  ["deps"] = true,
  ["recommended-src"] = true,
  ["wallz"] = true,
  ["wallz-thumbs"] = true,
  ["wallz-index.json"] = true,
  ["meta-packages"] = true,
}

local function keep_cache(name)
  if KEEP_CACHE[name] then return true end
  if name:match("%-target$") then return true end
  -- Staged session unit/desktop files generated during install.
  if name:match("%.service$") or name:match("%.target$") or name:match("%.desktop$") then
    return true
  end
  return false
end

-- User application preferences survive a reset: preferred apps and XDG
-- defaults are associations, not installed components.
local APP_PREFS = {
  S.CONFIG_HOME .. "/signal-de/apps.conf",
  S.CONFIG_HOME .. "/mimeapps.list",
  S.DATA_HOME .. "/applications/mimeapps.list",
}

-- Remove user settings, wallpapers, and asset caches (keeps system + builds).
function M.remove_user_state(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry = opts.dry_run == true
  local prefs = {}
  for _, p in ipairs(APP_PREFS) do prefs[p] = U.read(p) end

  local Config = require("signal.config_layout")
  local managed, managed_dirs, users, user_dirs = Config.config_paths()
  for _, p in ipairs(managed) do rm(p, dry, log, false) end
  for _, p in ipairs(managed_dirs) do rm(p, dry, log, true) end
  for _, p in ipairs(users) do rm(p, dry, log, false) end
  for _, p in ipairs(user_dirs) do rm(p, dry, log, true) end
  rm(S.HOME .. "/.signal-de-login-bg", dry, log, true)

  -- Remove user asset caches but keep compiled sources/builds.
  if U.exists(S.CACHE) then
    local p = io.popen("find " .. U.shell_quote(S.CACHE) ..
      " -mindepth 1 -maxdepth 1 -printf '%f\\n' 2>/dev/null")
    if p then
      for name in p:lines() do
        name = U.trim(name)
        if name ~= "" and not keep_cache(name) then
          rm(S.CACHE .. "/" .. name, dry, log, true)
        end
      end
      p:close()
    end
  end

  -- Restore preferred application associations.
  if not dry then
    for p, content in pairs(prefs) do
      if content ~= nil then
        U.mkdir(p:match("^(.*)/[^/]+$"))
        U.write(p, content)
      end
    end
  end
  return true
end

-- Reload the live Niri config so the freshly rendered scale/outputs take effect
-- immediately instead of waiting for a reboot.
local function reload_session()
  local sock = os.getenv("NIRI_SOCKET")
  if not sock or sock == "" then return end
  local bin = require("signal.deps").NIRI_BIN
  if not U.exists(bin) then return end
  U.run(bin .. " msg action load-config-file --path " ..
    U.shell_quote(S.CONFIG_HOME .. "/niri/config.kdl"), { log = "/dev/null" })
end

-- Re-bootstrap a fresh install state: theme defaults, three random wallpapers,
-- and every generated asset/palette for the new collection.
function M.bootstrap(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry = opts.dry_run == true
  local WP = require("signal.wallpapers")
  if dry then
    WP.install_defaults(log, { dry_run = true })
    log("would render theme and prepare wallpaper assets")
    return true
  end
  local ok, first = WP.install_defaults(log, {})
  if not ok then return false, first end
  require("signal.theme").render()
  local okp, errp = WP.prepare_all(log, { dry_run = false })
  if not okp then return false, errp end
  reload_session()
  return true, first
end

return M
