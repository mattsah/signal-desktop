-- Dynamic palette-matched Signal icon themes. The installed Signal-Candy-*
-- themes are the style base (flat shapes, folders, emblems); each palette
-- variant recolours those SVGs using the active theme's accent/semantic and
-- neutral colours, cached per palette signature and installed as
-- Signal-Dynamic-Dark / Signal-Dynamic-Light.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.VERSION = "6"
M.NAMES = { dark = "Signal-Dynamic-Dark", light = "Signal-Dynamic-Light" }
M.BASE = { dark = "Signal-Candy-Dark", light = "Signal-Candy-Light" }
local COLOR_KEYS = {
  "bg", "surface", "surface_alt", "fg", "muted", "border",
  "accent", "accent_fg", "urgent",
  "ansi1", "ansi2", "ansi3", "ansi4", "ansi5", "ansi6",
}
local TONE_KEYS = {
  "accent", "ansi2", "ansi4", "ansi6", "ansi3", "ansi5", "ansi1", "urgent",
  "muted", "fg",
}

local function clamp(v, lo, hi)
  if v < lo then return lo elseif v > hi then return hi end
  return v
end

local function user_icons()
  return S.HOME .. "/.local/share/icons"
end

local function base_dir(appearance)
  return user_icons() .. "/" .. M.BASE[appearance]
end

local function cache_root()
  return S.CACHE .. "/icon-themes"
end

local function palette_signature(appearance, pal)
  local h = 2166136261
  local function feed(s)
    for i = 1, #s do h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff end
  end
  local Build = require("signal.icon_theme_build")
  feed("icon-dynamic-v" .. M.VERSION .. "|base-v" .. Build.version() .. "|" ..
    tostring(appearance) .. "|")
  for _, k in ipairs(COLOR_KEYS) do feed(tostring(pal[k] or "") .. "|") end
  return string.format("%08x", h)
end

function M.cache_dir(appearance, pal)
  local sig = palette_signature(appearance, pal)
  return cache_root() .. "/" .. sig .. "/" .. M.NAMES[appearance], sig
end

local function cache_marker(sig)
  return M.VERSION .. "-" .. sig
end

local function installed_marker(sig, alias_sig)
  return cache_marker(sig) .. "-a" .. tostring(alias_sig or "none")
end

local function cache_ready(appearance, pal)
  local dir, sig = M.cache_dir(appearance, pal)
  if not U.exists(dir .. "/index.theme") then return nil, sig end
  if U.trim(U.read(dir .. "/.signal-version") or "") ~= cache_marker(sig) then
    return nil, sig
  end
  return dir, sig
end

local function hue_dist(a, b)
  local d = math.abs(a - b) % 360
  return d > 180 and 360 - d or d
end

-- Choose three palette tones in prominence order: the accent, then the most
-- contrasting semantic colour, then a third distinct colour far from both.
local function palette_tones(pal)
  local Auto = require("signal.autotheme")
  local cand = {}
  local function hsl_of(hex)
    local r, g, b = Auto.hex_to_rgb(hex)
    local h, s, l = Auto.rgb_to_hsl(r, g, b)
    return h, s, l
  end
  for _, k in ipairs(TONE_KEYS) do
    local hx = pal[k]
    if type(hx) == "string" and hx:match("^#%x%x%x%x%x%x$") then
      local h, s, l = hsl_of(hx)
      cand[#cand + 1] = { hex = hx:lower(), h = h, s = s, l = l }
    end
  end
  local t1 = (pal.accent or "#f05a56"):lower()
  local h1 = select(1, hsl_of(t1))
  local best2, best2d = nil, -1
  for _, c in ipairs(cand) do
    if c.hex ~= t1 then
      local score = hue_dist(c.h, h1) + c.s * 8
      if score > best2d then best2d, best2 = score, c end
    end
  end
  local t2 = best2 and best2.hex or t1
  local h2 = best2 and best2.h or h1
  local best3, best3d = nil, -1
  for _, c in ipairs(cand) do
    if c.hex ~= t1 and c.hex ~= t2 then
      local score = math.min(hue_dist(c.h, h1), hue_dist(c.h, h2)) + c.s * 4
      if score > best3d then best3d, best3 = score, c end
    end
  end
  local t3 = best3 and best3.hex or t2
  return { t1, t2, t3 }
end

local function make_recolor(mode, pal)
  local B = require("signal.icon_theme_build")
  local base = B.TONES[mode] or B.TONES.dark
  local tones = palette_tones(pal)
  local map = {}
  for i = 1, 3 do map[base[i]:lower()] = tones[i] end
  return function(text)
    return (text:gsub("#(%x%x%x%x%x%x)", function(hex)
      return map["#" .. hex:lower()] or ("#" .. hex)
    end))
  end
end

-- Build one cached palette-matched icon set. Skips if already cached. Aliases
-- are intentionally not baked into this cache: names are cached alongside the
-- launcher app cache and applied when the active theme is installed.

function M.generate(appearance, pal, log, opts)
  opts = opts or {}
  appearance = appearance == "light" and "light" or "dark"
  local ok_dir, sig = cache_ready(appearance, pal)
  if ok_dir then return ok_dir, sig, true end
  local base = base_dir(appearance)
  if not U.exists(base .. "/index.theme") then
    return nil, "Signal icon theme base is not installed"
  end
  local dir = M.cache_dir(appearance, pal)
  if opts.dry_run then return dir, sig, false end
  local tmp = dir .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000))
  U.rm(tmp)
  U.mkdir(tmp)
  local okcp = U.run("cp -a " .. U.shell_quote(base) .. "/. " .. U.shell_quote(tmp) .. "/",
    { log = "/dev/null" })
  if not okcp then
    U.rm(tmp)
    return nil, "could not copy base icon theme"
  end
  local recolor = make_recolor(appearance, pal)
  local p = io.popen("find " .. U.shell_quote(tmp) ..
    " -type f -name '*.svg' -print0 2>/dev/null")
  local count = 0
  if p then
    local data = p:read("*a") or ""
    p:close()
    local pos = 1
    while pos <= #data do
      local z = data:find("\0", pos, true)
      local path
      if z then path = data:sub(pos, z - 1); pos = z + 1
      else path = data:sub(pos); pos = #data + 1 end
      if path ~= "" then
        local text = U.read(path)
        if text then
          U.write(path, recolor(text))
          count = count + 1
        end
      end
    end
  end
  local index = U.read(tmp .. "/index.theme") or ""
  index = index:gsub("Name=[^\n]*", "Name=" .. M.NAMES[appearance], 1)
  index = index:gsub("Comment=[^\n]*",
    "Comment=Palette-matched Signal icon theme (" .. sig .. ")", 1)
  U.write(tmp .. "/index.theme", index)
  U.write(tmp .. "/.signal-version", cache_marker(sig) .. "\n")
  os.remove(tmp .. "/icon-theme.cache")
  U.run("gtk-update-icon-cache -q " .. U.shell_quote(tmp) ..
    " >/dev/null 2>&1 || true", { log = "/dev/null" })
  U.rm(dir)
  local okmv = os.rename(tmp, dir)
  if not okmv then
    U.run("mv " .. U.shell_quote(tmp) .. " " .. U.shell_quote(dir), { log = "/dev/null" })
  end
  if log then
    log(string.format("generated %s (%d SVGs) [%s]", M.NAMES[appearance], count, sig))
  end
  return dir, sig, false
end

-- Install a cached palette theme into ~/.local/share/icons using hardlinks,
-- then layer the cached semantic icon-name aliases on top.
local function install_theme(appearance, pal, log)
  local dir, sig = cache_ready(appearance, pal)
  if not dir then return nil end
  local IA = require("signal.icon_aliases")
  local alias_data = IA.ensure()
  local aliases = alias_data and alias_data.aliases or {}
  local alias_sig = alias_data and alias_data.signature or "none"
  local name = M.NAMES[appearance]
  local dest = user_icons() .. "/" .. name
  local marker = installed_marker(sig, alias_sig)
  if U.trim(U.read(dest .. "/.signal-version") or "") == marker and
     U.exists(dest .. "/index.theme") then
    return name, sig
  end
  U.rm(dest)
  U.mkdir(user_icons())
  local ok = U.run("cp -al " .. U.shell_quote(dir) .. " " .. U.shell_quote(dest) ..
    " 2>/dev/null || cp -a " .. U.shell_quote(dir) .. " " .. U.shell_quote(dest),
    { log = "/dev/null" })
  if not ok or not U.exists(dest .. "/index.theme") then
    U.rm(dest)
    return nil
  end
  local B = require("signal.icon_theme_build")
  B.apply_aliases(dest, aliases, log)
  U.write(dest .. "/.signal-version", marker .. "\n")
  U.run("gtk-update-icon-cache -q " .. U.shell_quote(dest) ..
    " >/dev/null 2>&1 || true", { log = "/dev/null" })
  return name, sig
end

function M.palette_from_theme(t)
  local pal = {}
  for _, k in ipairs(COLOR_KEYS) do pal[k] = t[k] end
  return pal
end

-- Ensure the active resolved theme's palette icons exist and are installed.
-- Returns the installed dynamic theme name or nil (caller falls back static).
function M.ensure_active(t, log)
  if not t then return nil end
  local appearance = t.appearance == "light" and "light" or "dark"
  local pal = M.palette_from_theme(t)
  local dir, sig = cache_ready(appearance, pal)
  if not dir then
    dir, sig = M.generate(appearance, pal, log)
    if not dir then return nil end
  end
  local name = install_theme(appearance, pal, log)
  return name, sig
end

-- Dynamic theme name for a resolved theme table if its installed marker
-- matches the table's palette; otherwise nil.
function M.installed_name(t)
  if not t then return nil end
  local appearance = t.appearance == "light" and "light" or "dark"
  local pal = M.palette_from_theme(t)
  local _, sig = M.cache_dir(appearance, pal)
  local alias_sig = require("signal.icon_aliases").signature()
  local name = M.NAMES[appearance]
  local dest = user_icons() .. "/" .. name
  if U.exists(dest .. "/index.theme") and
     U.trim(U.read(dest .. "/.signal-version") or "") ==
       installed_marker(sig, alias_sig) then
    return name
  end
  return nil
end

function M.is_warmed_for_wallpaper(path)
  local Auto = require("signal.autotheme")
  local wp = require("signal.wallpaper").expand(path)
  for _, appearance in ipairs({ "dark", "light" }) do
    for _, variant in ipairs(Auto.VARIANTS) do
      local pal = Auto.palette(wp, appearance, variant)
      if not pal then return false end
      if not cache_ready(appearance, pal) then return false end
    end
  end
  return true
end

-- Generate icon variants for one wallpaper. The currently selected palette
-- variant is built first so wallpaper switching can use it immediately; the
-- remaining variants finish in the background afterwards.
function M.warm_wallpaper(path, log, priority)
  local Auto = require("signal.autotheme")
  local wp = require("signal.wallpaper").expand(path)
  if not wp or not U.exists(wp) then return false, "wallpaper not found" end
  local okp = Auto.prepare(wp)
  if not okp then return false, "could not prepare wallpaper palette" end
  if not priority then
    local raw = require("signal.theme").load_raw()
    local current = Auto.palette(wp, raw.appearance, raw.palette_variant)
    if current then
      priority = { appearance = current.appearance, variant = current.variant }
    end
  end
  local order = {}
  local seen = {}
  local function add(appearance, variant)
    local key = appearance .. ":" .. variant
    if not seen[key] then
      seen[key] = true
      order[#order + 1] = { appearance = appearance, variant = variant }
    end
  end
  if priority and priority.appearance and priority.variant then
    add(priority.appearance, priority.variant)
    for _, variant in ipairs(Auto.VARIANTS) do
      add(priority.appearance, variant)
    end
    local other = priority.appearance == "light" and "dark" or "light"
    for _, variant in ipairs(Auto.VARIANTS) do add(other, variant) end
  else
    for _, appearance in ipairs({ "dark", "light" }) do
      for _, variant in ipairs(Auto.VARIANTS) do add(appearance, variant) end
    end
  end
  local all_ok = true
  for _, item in ipairs(order) do
    local pal = Auto.palette(wp, item.appearance, item.variant)
    if pal then
      local dir, err = M.generate(item.appearance, pal, log)
      if not dir then all_ok = false; if log then log("icon theme: " .. tostring(err)) end end
    else
      all_ok = false
    end
  end
  return all_ok
end

local function warm_pid_alive(pid_file)
  local pid = tonumber((U.read(pid_file) or ""):match("^%s*(%d+)"))
  if not pid then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find("signal-de-wallpaper", 1, true) ~= nil
end

-- Spawn the background pre-warmer for a wallpaper (called when adding or
-- discovering wallpapers). A per-wallpaper PID lock avoids duplicate workers.
function M.spawn_warm(path)
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return end
  U.mkdir(S.LOGS)
  local wp = require("signal.wallpaper").expand(path) or path
  local sha = require("signal.wallpapers").sha1(wp) or wp:gsub("[^%w]", "_")
  local pid_file = S.CACHE .. "/icon-warm-" .. sha .. ".pid"
  if warm_pid_alive(pid_file) then return end
  local inner = "echo $$ > " .. U.shell_quote(pid_file) ..
    "; exec " .. U.shell_quote(bin) .. " --prepare-icons " .. U.shell_quote(wp)
  os.execute("setsid sh -c " .. U.shell_quote(inner) .. " >> " ..
    U.shell_quote(S.LOGS .. "/icon-theme-warm.log") .. " 2>&1 < /dev/null &")
end

return M
