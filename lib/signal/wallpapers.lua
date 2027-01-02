-- Wallpaper library: explicit manifest + copied files in a hidden user dir.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.DIR = S.CACHE .. "/wallpaper-library"
M.LIST = S.CONFIG_HOME .. "/signal-de/wallpapers.list"
M.LIST_HEADER = "# Signal wallpaper library"
M.CARD_HEIGHT_RATIO = 0.26
M.CARD_MIP_FACTORS = { 1.0, 0.95, 0.9, 0.85, 0.8 }

local IMAGE_EXTS = {
  png = true, jpg = true, jpeg = true, webp = true, avif = true,
  bmp = true, gif = true, tif = true, tiff = true,
}

local function basename(path)
  return tostring(path or ""):match("([^/]+)$") or tostring(path or "")
end

function M.expand(path)
  if not path or path == "" then return nil end
  if path:sub(1, 2) == "~/" then return (S.HOME or "") .. path:sub(2) end
  return path
end

function M.is_image(path)
  local ext = tostring(path):lower():match("%.([^./]+)$")
  return ext ~= nil and IMAGE_EXTS[ext] == true
end

local canonical_cache = {}

local function canonical(path)
  local expanded = M.expand(path)
  if not expanded then return nil end
  if canonical_cache[expanded] then return canonical_cache[expanded] end
  if expanded:sub(1, #M.DIR + 1) == M.DIR .. "/" then
    canonical_cache[expanded] = expanded
    return expanded
  end
  if not U.exists(expanded) then return expanded end
  local ok, _, out = U.run("readlink -f " .. U.shell_quote(expanded) .. " 2>/dev/null",
                           { log = "/dev/null" })
  local result = expanded
  if ok then
    local p = (out or ""):match("^%s*(.-)%s*$")
    if p ~= "" then result = p end
  end
  canonical_cache[expanded] = result
  return result
end

local function read_manifest()
  local out, seen = {}, {}
  local header_ok = false
  local text = U.read(M.LIST)
  if not text then return out, false end
  for line in (text .. "\n"):gmatch("(.-)\n") do
    if line == M.LIST_HEADER then
      header_ok = true
    else
      local trimmed = line:match("^%s*(.-)%s*$")
      if trimmed ~= "" and not trimmed:match("^#") then
        local p = canonical(trimmed)
        if p and not seen[p] then
          seen[p] = true
          out[#out + 1] = p
        end
      end
    end
  end
  return out, header_ok
end

local function write_manifest(paths)
  U.mkdir(M.LIST:match("^(.*)/[^/]+$"))
  local lines = { M.LIST_HEADER }
  local seen = {}
  for _, path in ipairs(paths or {}) do
    local p = canonical(path)
    if p and not seen[p] then
      seen[p] = true
      lines[#lines + 1] = p
    end
  end
  return U.write(M.LIST, table.concat(lines, "\n") .. "\n")
end

function M.in_library(path)
  local p = canonical(path)
  return p ~= nil and p:sub(1, #M.DIR + 1) == M.DIR .. "/"
end

local function copy_to_library(source)
  local src = canonical(source)
  if not src or src == "" or not U.exists(src) then
    return nil, "File not found"
  end
  if not M.is_image(src) then return nil, "Not a supported image file" end
  local sha = M.sha1(src)
  if not sha then return nil, "Could not hash wallpaper" end
  local ext = tostring(src:match("%.([^./]+)$") or "jpg"):lower()
  U.mkdir(M.DIR)
  local dest = M.DIR .. "/" .. sha .. "." .. ext
  if canonical(dest) ~= src then
    local ok, _, out = U.run("cp -f -- " .. U.shell_quote(src) .. " " ..
      U.shell_quote(dest), { log = "/dev/null" })
    if not ok then
      return nil, "Could not copy wallpaper: " .. U.truncate(out or "", 160)
    end
    canonical_cache[dest] = dest
  end
  return dest
end

local function manifest_add(path)
  local paths = read_manifest()
  local p = canonical(path)
  if not p then return false end
  for _, existing in ipairs(paths) do
    if existing == p then return true end
  end
  paths[#paths + 1] = p
  return write_manifest(paths)
end

local function manifest_remove(path)
  local paths = read_manifest()
  local p = canonical(path)
  local kept, found = {}, false
  for _, existing in ipairs(paths) do
    if existing == p then found = true else kept[#kept + 1] = existing end
  end
  if not found then return false end
  write_manifest(kept)
  return true
end

-- Remove manifest entries whose copied image no longer exists/loads. Used by
-- periodic cache cleanup to repair libraries after manual deletions.
function M.prune_manifest(opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local paths = read_manifest()
  local kept, removed = {}, {}
  for _, path in ipairs(paths) do
    if U.exists(path) and M.is_image(path) then
      kept[#kept + 1] = path
    else
      removed[#removed + 1] = path
    end
  end
  if #removed > 0 and not dry_run then write_manifest(kept) end
  return removed
end

-- Explicit library order from the manifest (plus current as fallback).
function M.list(current)
  local paths = read_manifest()
  local entries, seen = {}, {}
  local function add(path)
    if not path or path == "" then return end
    local p = canonical(path)
    if p and not seen[p] and U.exists(p) and M.is_image(p) then
      seen[p] = true
      entries[#entries + 1] = p
    end
  end
  for _, p in ipairs(paths) do add(p) end
  local cur = current or (require("signal.theme").load_raw().wallpaper)
  if cur and cur ~= "" then add(cur) end
  return entries
end

local sha1_cache = {}

-- SHA-1 of the image bytes, memoized per path+mtime+size. All derived caches
-- (palettes, rendered thumbnails, previews) live under one directory named by
-- this hash so editing a file in place cannot collide with old derivatives.
function M.sha1(path)
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  if src:sub(1, #M.DIR + 1) == M.DIR .. "/" then
    local base = src:match("([^/]+)$") or ""
    local hash = base:match("^([0-9a-fA-F]+)%.[^.]+$")
    if hash and #hash == 40 then return hash:lower() end
  end
  local mt = M.mtime(src) or 0
  local sz = U.file_size(src) or 0
  local key = src .. ":" .. tostring(mt) .. ":" .. tostring(sz)
  if sha1_cache[key] then return sha1_cache[key] end
  local ok, _, out = U.run("sha1sum " .. U.shell_quote(src) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  local sha = (out or ""):match("^([0-9a-fA-F]+)")
  if not sha then return nil end
  sha = sha:lower()
  sha1_cache[key] = sha
  return sha
end

function M.cache_dir_for_sha(sha)
  if not sha or sha == "" then return nil end
  return S.CACHE .. "/wallpapers/" .. sha
end

function M.cache_dir(path)
  local sha = M.sha1(path)
  return M.cache_dir_for_sha(sha), sha
end

local function ensure_cache_dir(path)
  local dir, sha = M.cache_dir(path)
  if not dir then return nil, sha end
  U.mkdir(dir)
  return dir, sha
end

function M.add(path)
  local dest, err = copy_to_library(path)
  if not dest then return false, err end
  manifest_add(dest)
  M.spawn_prepare_path(dest)
  return true, dest
end

function M.remove(path)
  local p = canonical(path)
  if not p or p == "" then return false, "File not found" end
  if not manifest_remove(p) then return false, "Wallpaper is not in the library" end
  local sha = M.sha1(p)
  local icon_dirs = {}
  pcall(function()
    local Auto = require("signal.autotheme")
    local IconDyn = require("signal.icon_theme_dynamic")
    for _, appearance in ipairs({ "dark", "light" }) do
      for _, variant in ipairs(Auto.VARIANTS or {}) do
        local pal = Auto.palette(p, appearance, variant)
        if pal then
          local dir = IconDyn.cache_dir(appearance, pal)
          if dir and U.exists(dir) then icon_dirs[dir] = true end
        end
      end
    end
  end)
  if M.in_library(p) then os.remove(p) end
  if sha then
    local dir = M.cache_dir_for_sha(sha)
    if dir and U.exists(dir) then icon_dirs[dir] = true end
    local pid = S.CACHE .. "/icon-warm-" .. sha .. ".pid"
    if U.exists(pid) then os.remove(pid) end
  end
  for dir in pairs(icon_dirs) do
    os.execute("rm -rf " .. U.shell_quote(dir) .. " >/dev/null 2>&1")
  end
  return true, p
end

function M.mtime(path)
  local ok, _, out = U.run("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  return tonumber((out or ""):match("%d+"))
end

function M.stat(path)
  local expanded = M.expand(path)
  if not expanded or not U.exists(expanded) then return nil end
  local ok, _, out = U.run("stat -c '%Y:%s' " .. U.shell_quote(expanded) ..
    " 2>/dev/null", { log = "/dev/null" })
  if not ok then return nil end
  local mt, size = (out or ""):match("^(%d+):(%d+)")
  if not mt then return nil end
  return { mtime = tonumber(mt), size = tonumber(size) }
end

local VALID_MODES = { fill = true, fit = true, stretch = true, center = true, tile = true }

local function display_params(opts)
  opts = opts or {}
  local mode = tostring(opts.mode or "fill")
  if not VALID_MODES[mode] then mode = "fill" end
  local bg = tostring(opts.bg or "#000000")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#000000" end
  local w = tonumber(opts.width)
  local h = tonumber(opts.height)
  if not w or not h or w <= 0 or h <= 0 then
    w, h = require("signal.wallpaper").output_size()
  end
  return mode, bg, math.floor(w + 0.5), math.floor(h + 0.5)
end

-- Exact-output-size composed wallpaper image (cache path regardless of existence).
function M.display_cache_path(path, opts)
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  local dir = ensure_cache_dir(src)
  if not dir then return nil end
  local mode, bg, w, h = display_params(opts)
  return dir .. string.format("/display-v2-%s-%dx%d-%s.jpg", mode, w, h, bg:sub(2))
end

function M.display_image(path, opts)
  local dest = M.display_cache_path(path, opts)
  if not dest then return nil end
  if U.exists(dest) and U.file_size(dest) > 0 then return dest end
  local src = canonical(path)
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil end
  local mode, bg, w, h = display_params(opts)
  local ops
  if mode == "fill" then
    ops = "-thumbnail '" .. w .. "x" .. h .. "^' -gravity center -extent " .. w .. "x" .. h
  elseif mode == "fit" then
    ops = "-resize '" .. w .. "x" .. h .. "' -gravity center -background " ..
      U.shell_quote(bg) .. " -extent " .. w .. "x" .. h
  elseif mode == "stretch" then
    ops = "-resize '" .. w .. "x" .. h .. "!'"
  elseif mode == "center" then
    ops = "-gravity center -background " .. U.shell_quote(bg) .. " -extent " .. w .. "x" .. h
  else
    ops = "-write mpr:signaldisplay +delete -size " .. w .. "x" .. h ..
      " tile:mpr:signaldisplay"
  end
  local tmp = dest .. "." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999)) .. ".jpg"
  local cmd = tool .. " " .. U.shell_quote(src) ..
    " -auto-orient -strip -background " .. U.shell_quote(bg) .. " " .. ops ..
    " -alpha remove -alpha off -quality 85 " .. U.shell_quote("jpeg:" .. tmp) .. " 2>/dev/null"
  local ok = U.run(cmd, { log = "/dev/null" })
  if ok and U.exists(tmp) then
    os.rename(tmp, dest)
    if U.exists(dest) then return dest end
  end
  os.remove(tmp)
  return nil
end

local function warm_theme_variants_for(path, raw, log)
  local T = require("signal.theme")
  local Auto = require("signal.autotheme")
  if raw.theme_mode == "auto" then
    local order = { raw.appearance or "auto", "dark", "light" }
    local seen = {}
    for _, appearance in ipairs(order) do
      if not seen[appearance] then
        seen[appearance] = true
        for _, variant in ipairs(Auto.VARIANTS) do
          pcall(function()
            T.warm_wallpaper_cache(path, log, {
              appearance = appearance,
              palette_variant = variant,
            })
          end)
        end
      end
    end
  else
    pcall(function() T.warm_wallpaper_cache(path, log) end)
  end
end

-- Precompute everything derived from a wallpaper when it is first added:
-- both dark/light palettes, the display-resolution image, thumbnails and the
-- active palette's icon theme (remaining icon variants finish in background).
function M.prepare(path, opts)
  opts = opts or {}
  local src = canonical(path)
  if not src or not U.exists(src) then return nil, "File not found" end
  local sha = M.sha1(src)
  if not sha then return nil, "could not hash wallpaper" end
  local dir = M.cache_dir_for_sha(sha)
  U.mkdir(dir)
  local okp, perr = pcall(function()
    return require("signal.autotheme").prepare(src)
  end)
  if not okp then
    io.stderr:write("signal-de-wallpapers: palette prepare failed: " .. tostring(perr) .. "\n")
  end
  local raw = require("signal.theme").load_raw()
  local theme = require("signal.theme").load()
  pcall(function()
    M.display_image(src, {
      mode = opts.mode or raw.wallpaper_mode,
      bg = opts.bg or theme.bg,
      width = opts.screen_w_phys,
      height = opts.screen_h_phys,
    })
  end)
  M.thumbnail(src)
  local card_spec = opts.card_spec or M.selector_card_spec({
    mode = opts.mode or raw.wallpaper_mode,
    bg = opts.bg or theme.bg,
    screen_w = opts.screen_w,
  })
  pcall(function() M.prepare_card_thumbnails(src, card_spec) end)
  -- Warm the tiny Settings Appearance preview variants too so the card is
  -- instantly ready when the Appearance page opens or changes selection.
  pcall(function()
    local sw, sh = settings_screen_dims()
    local geo = M.settings_thumb_layout(M.SETTINGS_THUMB_WIDTH, sw, sh)
    local bg = theme.bg or "#161210"
    local seen = {}
    for _, mode in ipairs({ raw.wallpaper_mode or "fill",
      raw.login_wallpaper_mode or "fill" }) do
      if not seen[mode] then
        seen[mode] = true
        M.thumbnail_card(src, geo.full_w, geo.full_h, mode, bg, sw)
        M.thumbnail_card(src, geo.each_w, geo.each_h, mode, bg, sw)
      end
    end
  end)
  if not opts.skip_icon_warm then
    pcall(function()
      local IconDyn = require("signal.icon_theme_dynamic")
      if not IconDyn.is_warmed_for_wallpaper(src) then
        IconDyn.spawn_warm(src)
      end
    end)
  end
  if not opts.skip_theme_cache then
    pcall(function()
      warm_theme_variants_for(src, raw, function(line)
        io.stderr:write("signal-de-wallpapers: " .. tostring(line) .. "\n")
      end)
    end)
  end
  return dir, sha
end

local PREPARE_PID = S.CACHE .. "/wallpaper-prepare.pid"

local function pid_alive(pid)
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find("signal-de-wallpaper", 1, true) ~= nil
end

function M.prepare_worker_running()
  local pid = tonumber((U.read(PREPARE_PID) or ""):match("^%s*(%d+)"))
  return pid and pid_alive(pid) or false
end

local function prepare_pid_file(path)
  local src = canonical(path) or path
  local sha = M.sha1(src) or src:gsub("[^%w]", "_")
  return S.CACHE .. "/prepare-" .. sha .. ".pid"
end

function M.prepare_path_running(path)
  if not path or path == "" then return false end
  local pid = tonumber((U.read(prepare_pid_file(path)) or ""):match("^%s*(%d+)"))
  return pid and pid_alive(pid) or false
end

function M.spawn_prepare_path(path)
  if not path or path == "" then return end
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return end
  local pid_file = prepare_pid_file(path)
  if M.prepare_path_running(path) then return end
  U.mkdir(S.LOGS)
  local inner = "echo $$ > " .. U.shell_quote(pid_file) ..
    "; exec " .. U.shell_quote(bin) .. " --prepare " .. U.shell_quote(path)
  os.execute("setsid sh -c " .. U.shell_quote(inner) .. " >> " ..
    U.shell_quote(S.LOGS .. "/wallpaper-prepare.log") .. " 2>&1 < /dev/null &")
end

-- First install bootstraps three random Wallz wallpapers into the hidden
-- library directory and selects the first one when no wallpaper is configured.
-- It runs whenever the library is empty (a fresh install or a partial install
-- that never reached this step), never on a normal update that keeps its
-- wallpapers.
function M.install_defaults(log, opts)
  opts = opts or {}
  log = log or function() end
  if opts.dry_run then
    log("would install 3 random wallpapers from the Wallz collection")
    return true
  end
  local manifest = read_manifest()
  if #manifest > 0 then return true end
  local Wallz = require("signal.wallz")
  if not Wallz.available() then
    log("warning: Wallz wallpaper collection is not available")
    return true
  end
  local picks = Wallz.random_paths(3)
  local added = {}
  for _, path in ipairs(picks) do
    local ok, res = M.add(path)
    if not ok then
      return false, "could not install Wallz wallpaper: " .. tostring(res)
    end
    added[#added + 1] = res
    log("installed wallpaper: " .. basename(res))
  end
  local T = require("signal.theme")
  local raw = T.load_raw()
  local current = raw.wallpaper or ""
  local expanded = current ~= "" and require("signal.wallpaper").expand(current) or nil
  if #added > 0 and (current == "" or not (expanded and U.exists(expanded))) then
    T.set_many({ wallpaper = added[1] })
    log("configured default wallpaper: " .. added[1])
  end
  return true, added[1]
end

-- Synchronously prepare every wallpaper in the library so the first open of
-- the selector is cache-only: all dark/light palette variants, exact display
-- image, thumbnails, dynamic icon themes and theme caches for every palette
-- variant/appearance combination.
function M.prepare_all(log, opts)
  opts = opts or {}
  log = log or function() end
  local T = require("signal.theme")
  local raw = T.load_raw()
  local list = M.list(raw.wallpaper)
  if #list == 0 then
    log("no wallpapers found to prepare")
    return true
  end
  if opts.dry_run then
    for _, p in ipairs(list) do
      log("would prepare wallpaper: " .. p)
    end
    return true
  end
  local Auto = require("signal.autotheme")
  local IconDyn = require("signal.icon_theme_dynamic")
  local card_spec = M.selector_card_spec({ raw = raw })
  for _, p in ipairs(list) do
    local ok, err = M.prepare(p, {
      skip_theme_cache = true,
      skip_icon_warm = true,
      card_spec = card_spec,
    })
    if not ok then
      log("warning: could not prepare wallpaper " .. p .. ": " .. tostring(err))
    else
      local ok_icons, icon_err = IconDyn.warm_wallpaper(p, log)
      if not ok_icons then
        log("warning: icon themes for " .. p .. ": " .. tostring(icon_err))
      end
      warm_theme_variants_for(p, raw, log)
      log("  ✓ prepared wallpaper: " .. p)
    end
  end
  log("prepared " .. #list .. " wallpaper(s)")
  return true
end

-- Existing library wallpapers are warmed in the background so switching to
-- them is cache-only too; newly added files are queued in the background as
-- well and never block the selector UI.
function M.spawn_prepare_pending()
  local T = require("signal.theme")
  local IconDyn = require("signal.icon_theme_dynamic")
  local raw = T.load_raw()
  local theme = T.load()
  local card_spec = M.selector_card_spec({
    raw = raw, theme = theme,
    mode = raw.wallpaper_mode, bg = theme.bg,
  })
  local pending = {}
  for _, p in ipairs(M.list(raw.wallpaper)) do
    if not M.prepare_path_running(p) then
      local dir = M.cache_dir(p)
      local have_palettes = dir and U.exists(dir .. "/meta.conf") and
        U.exists(dir .. "/palette-dark-default.conf") and
        U.exists(dir .. "/palette-light-default.conf")
      local have_preview = dir and U.exists(dir .. "/preview-720x405.png")
      local display = M.display_cache_path(p, {
        mode = raw.wallpaper_mode,
        bg = theme.bg,
      })
      local have_display = display and U.exists(display)
      local have_icons = have_palettes and IconDyn.is_warmed_for_wallpaper(p)
      local have_cards = M.card_thumbnails_ready(p, card_spec)
      if not (have_palettes and have_preview and have_display and have_icons
          and have_cards) then
        pending[#pending + 1] = p
      end
    end
  end
  if #pending == 0 then return end
  if M.prepare_worker_running() then return end
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return end
  U.mkdir(S.LOGS)
  local args = {}
  for _, p in ipairs(pending) do args[#args + 1] = U.shell_quote(p) end
  local inner = "echo $$ > " .. U.shell_quote(PREPARE_PID) ..
    "; exec " .. U.shell_quote(bin) .. " --prepare " .. table.concat(args, " ")
  os.execute("setsid sh -c " .. U.shell_quote(inner) .. " >> " ..
    U.shell_quote(S.LOGS .. "/wallpaper-prepare.log") .. " 2>&1 < /dev/null &")
end

function M.thumbnail_path(path)
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  local dir = ensure_cache_dir(src)
  if not dir then return nil end
  return dir .. "/preview-720x405.png"
end

function M.thumbnail(path)
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil end
  local dir, sha = ensure_cache_dir(src)
  if not dir then return nil end
  local dest = dir .. "/preview-720x405.png"
  if U.exists(dest) then return dest end
  local cmd = tool .. " " .. U.shell_quote(src) ..
    " -auto-orient -thumbnail '720x405^' -gravity center -extent 720x405 " ..
    U.shell_quote(dest) .. " 2>/dev/null"
  local ok2 = U.run(cmd, { log = "/dev/null" })
  if ok2 and U.exists(dest) then return dest end
  return nil
end

-- Cache path for a UI-sized wallpaper card thumbnail (null if unavailable).
function M.thumbnail_card_path(path, w, h, mode, bg, screen_w)
  w = math.max(1, math.floor(tonumber(w) or 1280))
  h = math.max(1, math.floor(tonumber(h) or 720))
  local valid = { fill = true, fit = true, stretch = true, center = true, tile = true }
  mode = tostring(mode or "fill")
  if not valid[mode] then mode = "fill" end
  bg = tostring(bg or "#000000")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#000000" end
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  local dir = ensure_cache_dir(src)
  if not dir then return nil end
  local sw = math.floor((tonumber(screen_w) or 0) + 0.5)
  return dir .. "/thumb-" .. mode .. "-" .. w .. "x" .. h .. "-" ..
    bg:sub(2) .. "-s" .. sw .. ".jpg"
end

-- UI-sized JPEG thumbnails rendered exactly as the wallpaper will appear
-- with the active swaybg scaling mode. `screen_w` is the real desktop width so
-- center/tile previews keep the same proportional tile/image scale.
function M.thumbnail_card(path, w, h, mode, bg, screen_w)
  w = math.max(1, math.floor(tonumber(w) or 1280))
  h = math.max(1, math.floor(tonumber(h) or 720))
  mode = tostring(mode or "fill")
  local valid = { fill = true, fit = true, stretch = true, center = true, tile = true }
  if not valid[mode] then mode = "fill" end
  bg = tostring(bg or "#000000")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#000000" end
  local src = canonical(path)
  if not src or not U.exists(src) then return nil end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil end
  local dest = M.thumbnail_card_path(src, w, h, mode, bg, screen_w)
  if not dest then return nil end
  if U.exists(dest) then return dest end
  local sw = math.floor((tonumber(screen_w) or 0) + 0.5)

  local pre = ""
  if sw > 0 and w < sw then
    pre = string.format("-resize '%.6f%%' ", (w / sw) * 100)
  end

  local ops
  if mode == "fill" then
    ops = "-thumbnail '" .. w .. "x" .. h .. "^' -gravity center -extent " .. w .. "x" .. h
  elseif mode == "fit" then
    ops = "-resize '" .. w .. "x" .. h .. "' -gravity center -extent " .. w .. "x" .. h
  elseif mode == "stretch" then
    ops = "-resize '" .. w .. "x" .. h .. "!'"
  elseif mode == "center" then
    ops = pre .. "-gravity center -extent " .. w .. "x" .. h
  else
    ops = pre .. "-write mpr:signaltile +delete -size " .. w .. "x" .. h ..
      " tile:mpr:signaltile"
  end

  local tmp = dest .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999)) .. ".jpg"
  local cmd = tool .. " " .. U.shell_quote(src) ..
    " -auto-orient -background " .. U.shell_quote(bg) .. " " .. ops ..
    " -alpha remove -alpha off -quality 85 " .. U.shell_quote("jpeg:" .. tmp) ..
    " 2>/dev/null"
  local ok2 = U.run(cmd, { log = "/dev/null" })
  if ok2 and U.exists(tmp) and (U.file_size(tmp) or 0) > 0 then
    if os.rename(tmp, dest) and U.exists(dest) then return dest end
  end
  os.remove(tmp)
  return nil
end

-- Geometry used by the floating wallpaper selector's card deck. Kept here so
-- install/add preparation can pre-render exact matching thumbnails instead of
-- the selector generating them lazily on first display.
function M.selector_card_spec(opts)
  opts = opts or {}
  local T = require("signal.theme")
  local raw = opts.raw or T.load_raw()
  local theme = opts.theme or T.load()
  local mode = opts.mode or raw.wallpaper_mode or "fill"
  local bg = opts.bg or theme.bg or "#000000"
  local sw_logical, sh_logical = nil, nil
  local gtk_scale = nil
  local ok_d, Display = pcall(require, "signal.display")
  if ok_d and Display then
    local ok_l, lw, lh = pcall(Display.screen_logical_size)
    if ok_l and lw and lh then sw_logical, sh_logical = lw, lh end
    local ok_o, list = pcall(Display.outputs)
    if ok_o and type(list) == "table" then
      for _, out in ipairs(list) do
        if type(out.logical) == "table" then
          local scale = tonumber(out.logical.scale)
          if scale and scale > 0 then
            gtk_scale = math.ceil(scale - 0.0001)
            break
          end
        end
      end
    end
  end
  sw_logical = tonumber(opts.screen_w) or sw_logical or 1920
  sh_logical = tonumber(opts.screen_h) or sh_logical or 1080
  local device_scale = math.max(1,
    math.floor(tonumber(opts.device_scale) or gtk_scale or 1))
  local aspect = sw_logical / sh_logical
  local card_h = math.floor(sh_logical * M.CARD_HEIGHT_RATIO / 2) * 2
  local card_w = math.floor(card_h * aspect / 2) * 2
  return {
    card_w = card_w, card_h = card_h,
    device_scale = device_scale,
    card_px_w = card_w * device_scale,
    card_px_h = card_h * device_scale,
    screen_w = sw_logical,
    screen_px_w = sw_logical * device_scale,
    mode = mode, bg = bg,
  }
end

function M.card_thumbnail_dims(spec, factor)
  factor = tonumber(factor) or 1.0
  local w = math.max(1, math.floor(spec.card_px_w * factor + 0.5))
  local h = math.max(1, math.floor(spec.card_px_h * factor + 0.5))
  return w, h
end

function M.card_thumbnail_path(path, spec, factor)
  local w, h = M.card_thumbnail_dims(spec, factor)
  return M.thumbnail_card_path(path, w, h, spec.mode, spec.bg,
    spec.screen_px_w)
end

function M.card_thumbnails_ready(path, spec)
  for _, factor in ipairs(M.CARD_MIP_FACTORS) do
    local dest = M.card_thumbnail_path(path, spec, factor)
    if not dest or not U.exists(dest)
       or (U.file_size(dest) or 0) <= 0 then
      return false
    end
  end
  return true
end

function M.prepare_card_thumbnails(path, spec)
  for _, factor in ipairs(M.CARD_MIP_FACTORS) do
    local w, h = M.card_thumbnail_dims(spec, factor)
    M.thumbnail_card(path, w, h, spec.mode, spec.bg, spec.screen_px_w)
  end
end

-- Settings Appearance preview: thumbnails occupy the label column width.
-- With Use Desktop on, one full label-width thumbnail is shown; otherwise a
-- desktop thumbnail (top-left, drawn on top) overlaps a lockscreen thumbnail
-- (bottom-right) by 50% horizontally and vertically while sharing the same
-- combined label-width bounding box (allowing larger thumbnails).
M.SETTINGS_THUMB_WIDTH = 156

function M.settings_thumb_layout(width, screen_w, screen_h)
  width = math.max(16, math.floor(tonumber(width) or M.SETTINGS_THUMB_WIDTH + 0.5))
  local sw = tonumber(screen_w) or 1920
  local sh = tonumber(screen_h) or 1080
  if sw <= 0 or sh <= 0 then sw, sh = 1920, 1080 end
  local aspect = sh / sw
  local each_w = math.max(12, math.floor(width / 1.5 + 0.5))
  local each_h = math.max(7, math.floor(each_w * aspect + 0.5))
  local offset_y = math.max(1, math.floor(each_h * 0.5 + 0.5))
  local full_h = math.max(9, math.floor(width * aspect + 0.5))
  local total_h = math.max(full_h, each_h + offset_y)
  return {
    full_w = width, full_h = full_h,
    each_w = each_w, each_h = each_h,
    offset_x = width - each_w, offset_y = offset_y,
    total_h = total_h,
  }
end

local function settings_screen_dims(screen_w, screen_h)
  if screen_w and screen_h then return screen_w, screen_h end
  local ok, Display = pcall(require, "signal.display")
  if ok and Display then
    local ok_s, lw, lh = pcall(Display.screen_logical_size)
    if ok_s and lw and lh and lw > 0 and lh > 0 then return lw, lh end
  end
  return 1920, 1080
end

function M.settings_thumb_plan(raw, theme, width, screen_w, screen_h)
  raw = raw or require("signal.theme").load_raw()
  local W = require("signal.wallpaper")
  local LoginBg = require("signal.login_bg")
  screen_w, screen_h = settings_screen_dims(screen_w, screen_h)
  local width_px = tonumber(width) or M.SETTINGS_THUMB_WIDTH
  local geo = M.settings_thumb_layout(width_px, screen_w, screen_h)
  local use_desktop = tostring(raw.login_use_desktop or "1") ~= "0"
  local desktop_path = W.expand(raw.wallpaper)
  local lock_path, lock_mode = LoginBg.effective(raw)
  local desktop_mode = tostring(raw.wallpaper_mode or "fill")
  local bg = tostring((theme and theme.bg) or raw.bg or "#161210")
  local items = {}
  local function add(role, path, mode, x, y, w, h)
    if not path or path == "" then return end
    items[#items + 1] = {
      role = role, path = path, mode = mode or "fill",
      x = x, y = y, w = w, h = h, bg = bg, screen_w = screen_w,
    }
  end
  if use_desktop then
    add("desktop", desktop_path, desktop_mode, 0, 0, geo.full_w, geo.full_h)
  else
    -- Draw order: lockscreen first (behind), desktop last (on top).
    add("lockscreen", lock_path, lock_mode,
      geo.offset_x, geo.offset_y, geo.each_w, geo.each_h)
    add("desktop", desktop_path, desktop_mode, 0, 0, geo.each_w, geo.each_h)
  end
  for _, item in ipairs(items) do
    item.cache = M.thumbnail_card_path(item.path, item.w, item.h,
      item.mode, item.bg, item.screen_w)
  end
  return {
    layout = geo, items = items, use_desktop = use_desktop,
    width = geo.full_w, height = geo.total_h,
  }
end

function M.thumbnail_settings(raw, theme, width, screen_w, screen_h)
  local plan = M.settings_thumb_plan(raw, theme, width, screen_w, screen_h)
  for _, item in ipairs(plan.items) do
    M.thumbnail_card(item.path, item.w, item.h, item.mode, item.bg, item.screen_w)
  end
  return plan
end

return M
