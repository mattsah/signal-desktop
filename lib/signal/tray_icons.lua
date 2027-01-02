-- Fixed monochrome tray icon lookup. The bundled Signal-Tray-Dark/Light themes
-- contain single-color, heavier-stroke versions of every Signal icon; they are
-- generated once with the icon bundle and never recolored per wallpaper
-- palette. Missing app icons fall back through semantic aliases to the generic
-- executable icon instead of showing a blank tray slot.
local S = require("signal")
local U = require("signal.util")
local Build = require("signal.icon_theme_build")

local M = {}

M.NAMES = Build.TRAY_NAMES
M.GENERIC = { "application-x-executable", "applications-utilities" }
M.ICON_DIRS = {
  "apps/scalable", "devices/scalable", "preferences/scalable",
  "status/scalable", "mimetypes/scalable", "places/48", "places/16",
}

local function clean_name(name)
  name = U.trim(tostring(name or ""))
  if name == "" then return "" end
  return name:gsub("%.svg$", ""):gsub("%.png$", ""):gsub("%.xpm$", "")
end

function M.resolve_appearance(raw, auto_text)
  local mode = type(raw) == "table" and raw.appearance or "auto"
  mode = tostring(mode or "auto"):lower()
  if mode == "dark" or mode == "light" then return mode end
  local text = tostring(auto_text or "")
  local resolved = text:match("[\r\n]appearance=([^\r\n]+)") or
    text:match("^appearance=([^\r\n]+)") or ""
  resolved = U.trim(resolved):lower()
  return resolved == "light" and "light" or "dark"
end

function M.theme_dir(appearance)
  appearance = appearance == "light" and "light" or "dark"
  return S.HOME .. "/.local/share/icons/" .. M.NAMES[appearance]
end

function M.find(name, appearance, theme_dir)
  name = clean_name(name)
  if name == "" or name:find("/", 1, true) then return nil end
  local dir = theme_dir or M.theme_dir(appearance)
  for _, rel in ipairs(M.ICON_DIRS) do
    local path = dir .. "/" .. rel .. "/" .. name .. ".svg"
    if U.exists(path) then return path end
  end
  return nil
end

local function app_aliases()
  local aliases = {}
  local ok_ia, data = pcall(function()
    return require("signal.icon_aliases").peek()
  end)
  if ok_ia and type(data) == "table" and type(data.aliases) == "table" then
    for name, target in pairs(data.aliases) do aliases[name] = target end
  end
  for name, target in pairs(Build.APP_ICON_ALIASES or {}) do
    aliases[name] = target
  end
  return aliases
end

-- Resolve an installed app's themed icon to its fixed tray variant. Returns
-- the SVG path and the icon name that was matched.
function M.resolve(app, appearance, opts)
  opts = opts or {}
  appearance = appearance == "light" and "light" or "dark"
  local dir = opts.theme_dir or M.theme_dir(appearance)
  if not U.exists(dir .. "/index.theme") then return nil end
  app = type(app) == "table" and app or {}

  local raw_icon = U.trim(tostring(app.icon or ""))
  local base = raw_icon:match("([^/]+)$") or raw_icon
  local candidates, seen = {}, {}
  local function add(name)
    name = clean_name(name)
    if name ~= "" and not seen[name] then
      seen[name] = true
      candidates[#candidates + 1] = name
    end
  end
  if raw_icon ~= "" then add(base) end
  add(app.id)
  add(tostring(app.id or ""):gsub("%.desktop$", ""))

  local aliases = app_aliases()
  local function probe(name)
    if seen["probe:" .. name] then return nil end
    seen["probe:" .. name] = true
    local path = M.find(name, appearance, dir)
    if path then return path, name end
    local target = aliases[name]
    if target and target ~= name then
      local aliased = M.find(target, appearance, dir)
      if aliased then return aliased, target end
    end
    return nil
  end
  for _, name in ipairs(candidates) do
    local path, matched = probe(name)
    if path then return path, matched end
  end

  if opts.semantic ~= false then
    local existing = setmetatable({}, {
      __index = function(_, name)
        return M.find(name, appearance, dir) ~= nil or nil
      end,
    })
    local target = Build.semantic_icon(app, existing)
    if target then
      local path, matched = probe(target)
      if path then return path, matched end
    end
  end

  for _, generic in ipairs(M.GENERIC) do
    local path, matched = probe(generic)
    if path then return path, matched end
  end
  return nil
end

function M.name_from_path(path)
  return tostring(path or ""):match("([^/]+)%.svg$")
end

return M
