-- Semantic icon aliases for installed desktop entries, cached alongside the
-- launcher application cache so dynamic palette icon themes do not rescan
-- desktop entries or rebuild recoloured SVGs when apps change.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

M.VERSION = 1
M.CACHE_FILE = S.CACHE .. "/icon-aliases.json"

local function fnv_hash(text)
  local h = 2166136261
  for i = 1, #text do
    h = ((h ~ text:byte(i)) * 16777619) & 0xffffffff
  end
  return string.format("%08x", h)
end

local function base_dir()
  return S.HOME .. "/.local/share/icons/Signal-Candy-Dark"
end

local function valid(data)
  if type(data) ~= "table" or data.version ~= M.VERSION then return false end
  local B = require("signal.icon_theme_build")
  if data.base_version ~= B.version() then return false end
  return type(data.aliases) == "table"
end

function M.load()
  local text = U.read(M.CACHE_FILE)
  if not text or text == "" then return nil end
  local ok, data = pcall(function() return Json.decode(text) end)
  if not ok or not valid(data) then return nil end
  return data
end

function M.peek()
  return M.load()
end

local function existing_icons()
  local B = require("signal.icon_theme_build")
  local existing = {}
  local base = base_dir()
  if U.exists(base .. "/index.theme") then
    for name in pairs(B.icon_names(base)) do existing[name] = true end
  end
  -- Curated aliases are part of the base bundle; include their names so an
  -- app icon using one of those names is treated as already present.
  local dir = base .. "/apps/scalable"
  for name, target in pairs(B.APP_ICON_ALIASES or {}) do
    if existing[target] or U.exists(dir .. "/" .. target .. ".svg") then
      existing[name] = true
    end
  end
  return existing
end

function M.compute(entries, apps_hash)
  local B = require("signal.icon_theme_build")
  local existing = existing_icons()
  local list = entries
  if type(entries) == "table" and type(entries.list) == "table" then
    list = entries.list
  end
  local aliases = {}
  for _, entry in ipairs(list or {}) do
    if type(entry) == "table" and not entry.no_display then
      local icon = tostring(entry.icon or "")
      if icon ~= "" and not icon:find("/", 1, true) then
        icon = icon:gsub("%.svg$", ""):gsub("%.png$", ""):gsub("%.xpm$", "")
        if icon ~= "" and not existing[icon] and not aliases[icon] then
          local target = B.semantic_icon(entry, existing)
          if target then aliases[icon] = target end
        end
      end
    end
  end
  local keys = {}
  for name in pairs(aliases) do keys[#keys + 1] = name end
  table.sort(keys)
  local sig_lines = { "alias-v" .. M.VERSION .. "|base-v" .. B.version() }
  for _, name in ipairs(keys) do
    sig_lines[#sig_lines + 1] = name .. "=" .. aliases[name]
  end
  local signature = fnv_hash(table.concat(sig_lines, "\n"))
  return {
    version = M.VERSION,
    base_version = B.version(),
    apps_hash = tostring(apps_hash or ""),
    signature = signature,
    aliases = aliases,
  }
end

function M.save(data)
  U.mkdir(S.CACHE)
  local tmp = M.CACHE_FILE .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000))
  if not U.write(tmp, Json.encode(data) .. "\n") then
    os.remove(tmp)
    return false
  end
  if not os.rename(tmp, M.CACHE_FILE) then
    os.remove(tmp)
    return false
  end
  return true
end

-- Build/update the alias cache from the launcher entries. Callers normally pass
-- the entries + hash produced by the apps cache; omitting them falls back to
-- scanning the launcher cache once.
function M.ensure(entries, apps_hash)
  local current = M.load()
  if current and (apps_hash == nil or current.apps_hash == tostring(apps_hash)) then
    return current
  end
  if entries == nil then
    local Apps = require("signal.apps")
    entries = Apps.visible_entries()
    apps_hash = Apps.entries_hash and Apps.entries_hash() or nil
    current = M.load()
    if current and (apps_hash == nil or current.apps_hash == tostring(apps_hash)) then
      return current
    end
  end
  local data = M.compute(entries, apps_hash)
  M.save(data)
  return data
end

function M.rebuild(entries, apps_hash)
  local data = M.compute(entries, apps_hash)
  M.save(data)
  return data
end

function M.signature()
  local data = M.load()
  return data and data.signature or "none"
end

return M
