-- Central ownership manifest for user-level/source-installed artifacts.
-- Read by install/update reconciliation so removing or replacing a component
-- cleans up what Signal installed without accumulating per-app migrations.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")
local Sudo = require("signal.sudo")

local M = {}

M.FILE = S.USER_CONFIG .. "/installed.json"
M.VERSION = 1

local function empty_manifest()
  return { version = M.VERSION, components = {} }
end

function M.load()
  local text = U.read(M.FILE)
  if not text or text == "" then return empty_manifest() end
  local ok, data = pcall(function() return Json.decode(text) end)
  if not ok or type(data) ~= "table" or type(data.components) ~= "table" then
    return empty_manifest()
  end
  data.version = M.VERSION
  return data
end

function M.save(data)
  data = data or empty_manifest()
  data.version = M.VERSION
  data.components = data.components or {}
  U.mkdir(S.USER_CONFIG)
  local tmp = M.FILE .. ".tmp"
  if not U.write(tmp, Json.encode(data) .. "\n") then return false end
  if not os.rename(tmp, M.FILE) then
    os.remove(tmp)
    return false
  end
  return true
end

local function dedupe(list)
  local seen, out = {}, {}
  for _, item in ipairs(list or {}) do
    item = tostring(item or "")
    if item ~= "" and not seen[item] then
      seen[item] = true
      out[#out + 1] = item
    end
  end
  table.sort(out)
  return out
end

local function merge_lists(old, new)
  local combined = {}
  for _, item in ipairs(old or {}) do combined[#combined + 1] = item end
  for _, item in ipairs(new or {}) do combined[#combined + 1] = item end
  return dedupe(combined)
end

function M.record(id, spec)
  id = tostring(id or "")
  if id == "" then return false end
  spec = spec or {}
  local data = M.load()
  local comp = data.components[id] or {}
  for _, field in ipairs({ "kind", "name", "package", "source", "version" }) do
    if spec[field] ~= nil then comp[field] = spec[field] end
  end
  for _, field in ipairs({ "files", "dirs", "desktop_ids", "user_files", "user_dirs" }) do
    comp[field] = merge_lists(comp[field], spec[field])
  end
  data.components[id] = comp
  return M.save(data)
end

function M.forget(id)
  local data = M.load()
  if data.components[id] == nil then return true end
  data.components[id] = nil
  return M.save(data)
end

function M.record_app(app)
  if not app or not app.id then return false end
  local files, dirs, desktop_ids = {}, {}, {}
  local function add(list, value)
    if value and value ~= "" then list[#list + 1] = value end
  end
  if app.binary then add(files, app.binary) end
  if app.desktop_file then
    local id = app.desktop_id or (app.id .. ".desktop")
    add(desktop_ids, id)
    add(files, S.HOME .. "/.local/share/applications/" .. id)
  end
  for _, entry in ipairs(app.desktop_files or {}) do
    local id = entry.id or (app.id .. ".desktop")
    add(desktop_ids, id)
    add(files, S.HOME .. "/.local/share/applications/" .. id)
  end
  for _, id in ipairs(app.desktop_ids or {}) do
    add(desktop_ids, id)
    add(files, S.HOME .. "/.local/share/applications/" .. id)
  end
  if app.icon_file then
    add(files, S.HOME .. "/.local/share/icons/hicolor/512x512/apps/" ..
      (app.icon_name or app.id) .. ".png")
  end
  for _, file in ipairs(app.install_files or {}) do
    add(files, file.dst)
  end
  local extra = app.artifacts or {}
  for _, path in ipairs(extra.files or {}) do add(files, path) end
  for _, path in ipairs(extra.dirs or {}) do add(dirs, path) end
  add(dirs, app.source_dir)
  add(dirs, app.target_dir)
  return M.record(app.id, {
    kind = "source",
    name = app.name,
    package = app.package,
    source = app.source,
    version = app.git_ref or app.version or "source",
    files = files,
    dirs = dirs,
    desktop_ids = desktop_ids,
  })
end

local function under_home(path)
  return path:sub(1, #S.HOME + 1) == S.HOME .. "/"
end

local function safe_user_path(path)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then return false end
  if path:find("/../", 1, true) or path:find("/./", 1, true) then return false end
  if not under_home(path) then return false end
  for _, keep in ipairs({ S.HOME, S.CONFIG_HOME, S.CACHE, S.DATA_HOME, S.LOCAL_BIN }) do
    if path == keep then return false end
  end
  return true
end

local function safe_root_path(path)
  if type(path) ~= "string" or path:sub(1, 1) ~= "/" then return false end
  if path:find("/../", 1, true) or path:find("/./", 1, true) then return false end
  return path:match("^/usr/") ~= nil or path:match("^/etc/") ~= nil
    or path:match("^/var/") ~= nil
end

local function remove_path(path, is_dir, dry_run, log)
  local root = not under_home(path)
  if root and not safe_root_path(path) then
    log("skipped unsafe recorded path: " .. tostring(path))
    return false
  end
  if not root and not safe_user_path(path) then
    log("skipped unsafe recorded path: " .. tostring(path))
    return false
  end
  if not (U.exists(path) or U.is_link(path)) then return false end
  if dry_run then
    log((is_dir and "would remove directory: " or "would remove file: ") .. path)
    return true
  end
  local cmd = (root and Sudo.prefix() or "") .. "rm " ..
    (is_dir and "-rf" or "-f") .. " -- " .. U.shell_quote(path)
  local ok = U.run(cmd, { log = "/dev/null" })
  if not ok then
    log("could not remove recorded path: " .. path)
    return false
  end
  return true
end

local function clean_mimeapps(desktop_ids, log, opts)
  if #desktop_ids == 0 then return false end
  local removed = {}
  for _, id in ipairs(desktop_ids) do removed[id] = true end
  local Apps = require("signal.apps")
  if Apps.refresh then pcall(Apps.refresh) end
  local files, seen = {}, {}
  local function add_file(path)
    if path and path ~= "" and not seen[path] and U.exists(path) then
      seen[path] = true
      files[#files + 1] = path
    end
  end
  add_file(S.CONFIG_HOME .. "/mimeapps.list")
  add_file(S.HOME .. "/.local/share/applications/mimeapps.list")
  for part in (os.getenv("XDG_CURRENT_DESKTOP") or ""):gmatch("[^:]+") do
    add_file(S.CONFIG_HOME .. "/" .. part .. "-mimeapps.list")
  end
  local function fallback_for(key)
    local def = nil
    for _, role in ipairs(Apps.roles and Apps.roles() or {}) do
      for _, mime in ipairs(role.mimes or {}) do
        if mime == key then def = role; break end
      end
      if def then break end
    end
    return def and Apps.preferred_id(def.id) or nil
  end
  local any = false
  for _, path in ipairs(files) do
    local text = U.read(path)
    if text and text:find("=.*desktop", 1) then
      local out, changed = {}, false
      for line in (text .. "\n"):gmatch("(.-)\r?\n") do
        local key, rest = line:match("^([^=]+)=(.*)$")
        if key then
          local tokens = {}
          local stripped = false
          for token in (rest .. ";"):gmatch("([^;]*);") do
            token = token:match("^%s*(.-)%s*$")
            if token ~= "" then
              if removed[token] then
                stripped = true
              else
                tokens[#tokens + 1] = token
              end
            end
          end
          if stripped then
            changed = true
            if #tokens == 0 then
              local fallback = fallback_for(key:match("^%s*(.-)%s*$"))
              if fallback then tokens[1] = fallback end
            end
            if #tokens > 0 then
              line = key .. "=" .. table.concat(tokens, ";") .. ";"
            else
              line = nil
            end
          end
        end
        if line then out[#out + 1] = line end
      end
      if changed then
        if opts.dry_run then
          log("would update desktop defaults in " .. path)
        elseif U.write(path, table.concat(out, "\n") .. (out[#out] == "" and "" or "\n")) then
          log("updated desktop defaults in " .. path)
        end
        any = true
      end
    end
  end
  return any
end

function M.desired_components(selection)
  local Rec = require("signal.recommended_apps")
  local data = M.load()
  local desired = {
    niri = true,
    alacritty = true,
    ["xwayland-satellite"] = true,
    gtklock = true,
    session = true,
    config = true,
    fonts = true,
    ["icon-themes"] = true,
    ["theme-assets"] = true,
  }
  for _, id in ipairs(selection or Rec.load_selection() or {}) do
    if Rec.BY_ID[id] then desired[id] = true end
  end
  -- ReGreet is left in place once installed: greetd may reference it, and
  -- de-selecting it should not break an existing login manager.
  if data.components.regreet then desired.regreet = true end
  return desired
end

function M.reconcile(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local data = M.load()
  if next(data.components) == nil then return true end
  local desired = opts.desired or M.desired_components(opts.selection)
  local removed_desktop_ids = {}
  local changed = false
  for id, comp in pairs(data.components) do
    if not desired[id] then
      changed = true
      local count = 0
      if comp.kind ~= "apt" then
        for _, path in ipairs(comp.files or {}) do
          if remove_path(path, false, dry_run, log) then count = count + 1 end
        end
        for _, path in ipairs(comp.dirs or {}) do
          if remove_path(path, true, dry_run, log) then count = count + 1 end
        end
      end
      for _, desktop_id in ipairs(comp.desktop_ids or {}) do
        removed_desktop_ids[#removed_desktop_ids + 1] = desktop_id
      end
      if not dry_run then data.components[id] = nil end
      log(string.format("%s component %s (%d artifact%s%s)",
        dry_run and "would remove" or "removed", id, count,
        count == 1 and "" or "s", comp.kind == "apt" and ", apt-managed" or ""))
    end
  end
  if changed and not dry_run then M.save(data) end
  if #removed_desktop_ids > 0 then
    clean_mimeapps(removed_desktop_ids, log, opts)
  end
  return true
end

-- Remove every recorded component. Managed files/dirs are removed by default;
-- user-editable config/overlay files are kept unless opts.purge is true. APT
-- components only drop their desktop defaults; package removal is handled by
-- the uninstaller through the signal-de metapackage.
function M.uninstall(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local purge = opts.purge == true
  local data = M.load()
  local removed = 0
  local removed_desktop_ids = {}
  for id, comp in pairs(data.components) do
    local count = 0
    if comp.kind ~= "apt" then
      for _, path in ipairs(comp.files or {}) do
        if remove_path(path, false, dry_run, log) then count = count + 1 end
      end
      for _, path in ipairs(comp.dirs or {}) do
        if remove_path(path, true, dry_run, log) then count = count + 1 end
      end
      if purge then
        for _, path in ipairs(comp.user_files or {}) do
          if remove_path(path, false, dry_run, log) then count = count + 1 end
        end
        for _, path in ipairs(comp.user_dirs or {}) do
          if remove_path(path, true, dry_run, log) then count = count + 1 end
        end
      end
    end
    for _, desktop_id in ipairs(comp.desktop_ids or {}) do
      removed_desktop_ids[#removed_desktop_ids + 1] = desktop_id
    end
    removed = removed + count
    if not dry_run then data.components[id] = nil end
    log(string.format("%s component %s (%d artifact%s%s)",
      dry_run and "would remove" or "removed", id, count,
      count == 1 and "" or "s", comp.kind == "apt" and ", apt-managed" or ""))
  end
  if not dry_run then
    if U.exists(M.FILE) then os.remove(M.FILE) end
  elseif U.exists(M.FILE) then
    log("would remove installation manifest: " .. M.FILE)
  end
  if #removed_desktop_ids > 0 then
    clean_mimeapps(removed_desktop_ids, log, opts)
  end
  return true, removed
end

return M
