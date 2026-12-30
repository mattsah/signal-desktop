-- Wallz wallpaper collection cache: shallow clone, catalog and thumbnails.
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")

local M = {}

M.URL = "https://github.com/fr0st-xyz/wallz.git"
M.BRANCH = "main"
M.DIR = S.CACHE .. "/wallz"
M.INDEX = S.CACHE .. "/wallz-index.json"
M.THUMB_W = 480
M.THUMB_H = 270

local catalog_cache = nil
local version_cache = nil

local function base_name(path)
  return tostring(path or ""):match("([^/]+)$") or tostring(path or "")
end

function M.available()
  return U.exists(M.DIR)
end

function M.ensure(log, opts)
  opts = opts or {}
  log = log or function() end
  if opts.dry_run then
    log("would clone/update Wallz wallpaper collection in " .. M.DIR)
    return true
  end
  local git = U.which("git")
  if not git then return false, "git is required to clone Wallz wallpapers" end
  U.mkdir(S.CACHE)
  if U.exists(M.DIR .. "/.git") then
    log("updating Wallz wallpaper cache")
    local ok = U.run("git -C " .. U.shell_quote(M.DIR) ..
      " fetch --quiet --depth 1 origin " .. U.shell_quote(M.BRANCH) ..
      " && git -C " .. U.shell_quote(M.DIR) ..
      " reset --hard --quiet FETCH_HEAD", { log = "/dev/null" })
    if not ok then
      log("warning: could not update Wallz cache; using existing clone")
    end
    catalog_cache, version_cache = nil, nil
    M.prune_thumbnails(log)
    return true
  end
  if U.exists(M.DIR) then U.rm(M.DIR) end
  log("cloning Wallz wallpaper collection into " .. M.DIR)
  local ok, _, out = U.run("git clone --quiet --depth 1 --branch " ..
    U.shell_quote(M.BRANCH) .. " " .. U.shell_quote(M.URL) .. " " ..
    U.shell_quote(M.DIR), { log = "/dev/null" })
  if not ok then
    U.rm(M.DIR)
    return false, "could not clone Wallz wallpapers: " .. U.truncate(out, 240)
  end
  catalog_cache, version_cache = nil, nil
  M.prune_thumbnails(log)
  return true
end

function M.version()
  if version_cache ~= nil then return version_cache end
  local ok, _, out = U.run("git -C " .. U.shell_quote(M.DIR) ..
    " rev-parse --short=12 HEAD 2>/dev/null", { log = "/dev/null" })
  local value = ok and U.trim(out) or ""
  if value == "" then value = "local" end
  version_cache = value
  return value
end

local function is_catalog_image(name)
  local ext = tostring(name):lower():match("%.([^./]+)$")
  return ext == "png" or ext == "jpg" or ext == "jpeg" or
    ext == "webp" or ext == "avif" or ext == "bmp"
end

function M.catalog()
  if catalog_cache then return catalog_cache end
  local groups, by_name = {}, {}
  if not U.exists(M.DIR) then
    catalog_cache = groups
    return groups
  end
  local ok, _, text = U.run("find " .. U.shell_quote(M.DIR) ..
    " -mindepth 2 -maxdepth 2 -type f -print 2>/dev/null | LC_ALL=C sort",
    { log = "/dev/null" })
  if not ok then
    catalog_cache = groups
    return groups
  end
  local prefix = M.DIR .. "/"
  for line in ((text or "") .. "\n"):gmatch("(.-)\n") do
    line = U.trim(line)
    if line ~= "" and line:sub(1, #prefix) == prefix then
      local rel = line:sub(#prefix + 1)
      local folder, name = rel:match("^([^/]+)/(.+)$")
      if folder and name and folder:sub(1, 1) ~= "." and
         is_catalog_image(name) then
        local group = by_name[folder]
        if not group then
          group = { name = folder, images = {} }
          by_name[folder] = group
          groups[#groups + 1] = group
        end
        group.images[#group.images + 1] = {
          path = line,
          name = name,
          folder = folder,
          rel = rel,
        }
      end
    end
  end
  for _, group in ipairs(groups) do
    table.sort(group.images, function(a, b)
      return a.name:lower() < b.name:lower()
    end)
  end
  table.sort(groups, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  catalog_cache = groups
  return groups
end

function M.all_images()
  local out = {}
  for _, group in ipairs(M.catalog()) do
    for _, image in ipairs(group.images) do
      out[#out + 1] = image
    end
  end
  return out
end

function M.random_paths(count)
  local images = M.all_images()
  local picks = {}
  count = math.min(tonumber(count) or 3, #images)
  math.randomseed(os.time() + math.floor((os.clock() or 0) * 1000000))
  for _ = 1, count do
    local idx = math.random(1, #images)
    picks[#picks + 1] = images[idx].path
    table.remove(images, idx)
  end
  return picks
end

local function hash_text(text)
  local h = 2166136261
  for i = 1, #text do
    h = ((h ~ text:byte(i)) * 16777619) & 0xffffffff
  end
  return string.format("%08x", h)
end

function M.thumb_path(path, w, h)
  w = math.max(1, math.floor(tonumber(w) or 480))
  h = math.max(1, math.floor(tonumber(h) or 270))
  local rel = tostring(path or "")
  if rel:sub(1, #M.DIR + 1) == M.DIR .. "/" then
    rel = rel:sub(#M.DIR + 2)
  end
  local dir = S.CACHE .. "/wallz-thumbs/" .. M.version()
  return dir .. "/" .. hash_text(rel) .. "-" .. tostring(w) .. "x" ..
    tostring(h) .. ".jpg"
end

function M.thumbnail(path, w, h)
  if not path or not U.exists(path) then return nil end
  local dest = M.thumb_path(path, w, h)
  if U.exists(dest) and U.file_size(dest) > 0 then return dest end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil end
  w = math.max(1, math.floor(tonumber(w) or 480))
  h = math.max(1, math.floor(tonumber(h) or 270))
  U.mkdir(dest:match("^(.*)/[^/]+$"))
  local tmp = dest .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999)) .. ".jpg"
  local cmd = U.shell_quote(tool) .. " -define jpeg:size=960x540 " ..
    U.shell_quote(path) ..
    " -auto-orient -strip -thumbnail '" .. tostring(w) .. "x" .. tostring(h) ..
    "^' -gravity center -extent " .. tostring(w) .. "x" .. tostring(h) ..
    " -quality 85 " .. U.shell_quote("jpeg:" .. tmp) .. " 2>/dev/null"
  local ok = U.run(cmd, { log = "/dev/null" })
  if ok and U.exists(tmp) then
    os.rename(tmp, dest)
    if U.exists(dest) then return dest end
  end
  os.remove(tmp)
  return nil
end

function M.hash_index(log, opts)
  opts = opts or {}
  log = log or function() end
  if opts.dry_run then
    log("would index Wallz wallpaper hashes")
    return {}
  end
  local version = M.version()
  local cached = U.read(M.INDEX)
  if cached and cached ~= "" then
    local ok, data = pcall(JSON.decode, cached)
    if ok and type(data) == "table" and data.version == version and
       type(data.hashes) == "table" then
      return data.hashes
    end
  end
  local hashes = {}
  local images = M.all_images()
  if #images == 0 then return hashes end
  local ok, _, out = U.run("find " .. U.shell_quote(M.DIR) ..
    " -mindepth 2 -maxdepth 2 -type f -print0 2>/dev/null | " ..
    "xargs -0 -r sha1sum 2>/dev/null", { log = "/dev/null" })
  if ok then
    local prefix = M.DIR .. "/"
    for line in (out or ""):gmatch("[^\n]+") do
      local hash = line:sub(1, 40)
      local path = line:sub(43)
      if hash:match("^[0-9a-fA-F]+$") and path:sub(1, #prefix) == prefix then
        hashes[path:sub(#prefix + 1)] = hash:lower()
      end
    end
  end
  local tmp = M.INDEX .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
  if U.write(tmp, JSON.encode({ version = version, hashes = hashes }) .. "\n") then
    os.rename(tmp, M.INDEX)
  else
    os.remove(tmp)
  end
  return hashes
end

function M.prune_thumbnails(log)
  log = log or function() end
  local root = S.CACHE .. "/wallz-thumbs"
  if not U.exists(root) then return end
  local current = M.version()
  local p = io.popen("find " .. U.shell_quote(root) ..
    " -mindepth 1 -maxdepth 1 -type d -printf '%f\\n' 2>/dev/null")
  if not p then return end
  local stale = {}
  for name in p:lines() do
    name = U.trim(name)
    if name ~= "" and name ~= current then stale[#stale + 1] = name end
  end
  p:close()
  for _, name in ipairs(stale) do
    U.rm(root .. "/" .. name)
    log("removed old Wallz thumbnails: " .. name)
  end
end

function M.generate_thumbnails(log, opts)
  opts = opts or {}
  log = log or function() end
  if opts.dry_run then
    log("would generate preview thumbnails for the Wallz collection")
    return true
  end
  local images = M.all_images()
  if #images == 0 then return true end
  local generated, cached, failed = 0, 0, 0
  log("generating preview thumbnails for " .. tostring(#images) ..
    " Wallz wallpapers")
  for i, image in ipairs(images) do
    local dest = M.thumb_path(image.path, M.THUMB_W, M.THUMB_H)
    if U.exists(dest) and U.file_size(dest) > 0 then
      cached = cached + 1
    elseif M.thumbnail(image.path, M.THUMB_W, M.THUMB_H) then
      generated = generated + 1
    else
      failed = failed + 1
    end
    if i % 50 == 0 then
      log("  preview thumbnails " .. tostring(i) .. "/" .. tostring(#images))
    end
  end
  M.prune_thumbnails(log)
  log("Wallz thumbnails ready (" .. tostring(generated) .. " generated, " ..
    tostring(cached) .. " cached" ..
    (failed > 0 and (", " .. tostring(failed) .. " failed") or "") .. ")")
  return true
end

return M
