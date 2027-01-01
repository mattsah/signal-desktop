-- Shared login background (ReGreet + lock screen): resolves the desktop (or
-- dedicated login) wallpaper, scales it to the exact output size, and copies it
-- into a world-readable directory so both the user lock screen and the _greetd
-- login greeter can load it. The frosted glass disc is no longer baked into the
-- image; it is drawn as a CSS element by the greeter and lock screen themes so
-- the wallpaper is the real, pre-cached wallpaper.
local S = require("signal")
local U = require("signal.util")

local M = {}

local screen_cache = nil

local function screen_size()
  local now = os.time()
  if screen_cache and now - screen_cache.at < 5 then
    return screen_cache.w, screen_cache.h
  end
  local w, h = 1920, 1080
  local ok, Display = pcall(require, "signal.display")
  if ok and Display then
    local lw, lh = Display.primary_logical_size()
    if not lw then lw, lh = Display.screen_logical_size() end
    if lw and lh then w, h = lw, lh end
  end
  screen_cache = { at = now, w = w, h = h }
  return w, h
end

function M.effective(raw)
  raw = raw or require("signal.theme").load_raw()
  local W = require("signal.wallpaper")
  local use_desktop = tostring(raw.login_use_desktop or "1") ~= "0"
  local mode, src
  if use_desktop then
    src = W.expand(raw.wallpaper)
    mode = raw.wallpaper_mode or "fill"
  else
    src = raw.login_wallpaper and raw.login_wallpaper ~= ""
      and W.expand(raw.login_wallpaper) or nil
    if not src or not U.exists(src) then src = W.expand(raw.wallpaper) end
    mode = raw.login_wallpaper_mode or "fill"
  end
  return src, mode or "fill", use_desktop
end

local MODES = { fill = true, fit = true, stretch = true, center = true, tile = true }

-- Palette for the lock/login surfaces. When the effective login wallpaper
-- matches the desktop wallpaper this is exactly the desktop theme palette;
-- when a custom login wallpaper is set, derive its own auto palette (respecting
-- the requested appearance and palette variant) so lock/login colors match the
-- lock wallpaper without changing the desktop palette.
function M.palette(raw, base_theme)
  raw = raw or require("signal.theme").load_raw()
  if raw.lock_palette then return raw end
  local base = base_theme or require("signal.theme").load()
  local src = M.effective(raw)
  if not src or not U.exists(src) then return base end
  local desktop = require("signal.wallpaper").expand(raw.wallpaper)
  if desktop and src == desktop then return base end
  local requested_appearance = raw.appearance_mode or raw.appearance or "auto"
  local ok, pal = pcall(function()
    return require("signal.autotheme").palette(
      src, requested_appearance, raw.palette_variant)
  end)
  if not ok or not pal then return base end
  local out = {}
  for k, v in pairs(base) do out[k] = v end
  for _, key in ipairs(require("signal.theme").COLOR_VARS) do
    if pal[key] then out[key] = pal[key] end
  end
  out.appearance = pal.appearance or out.appearance
  out.is_dark = out.appearance ~= "light"
  out.lock_palette = true
  return out
end

-- Disc + clock/date sizing in logical px. Shared by the lock screen and the
-- login greeter so they stay pixel-identical and scale with resolution: the
-- disc is a fixed fraction of the smaller screen dimension, and the clock/date
-- scale from the disc so the clock, date, and form always fit inside the circle
-- with comfortable padding (≈4-5x the theme spacing).
function M.geometry(w, h)
  w = tonumber(w) or 1920
  h = tonumber(h) or 1080
  local s = math.min(w, h)
  local disc = math.max(600, math.floor(s * 0.55 + 0.5))
  local clock = math.floor(disc * 0.12 + 0.5)
  local date = math.floor(clock * 0.28 + 0.5)
  return {
    disc = disc,
    radius = math.floor(disc / 2 + 0.5),
    clock = clock,
    date = date,
  }
end

function M.screen_geometry()
  local w, h = screen_size()
  return M.geometry(w, h)
end

-- Return the exact-output-size wallpaper, copied into the world-readable login
-- directory (~/.signal-de-login-bg) so the _greetd user can read it. The scaled
-- source is the session's own display cache, so login and unlock show the same
-- image; it is pre-warmed with the rest of the wallpaper caches, so locking no
-- longer blocks on ImageMagick composition.
function M.prepare(raw, log, palette)
  raw = raw or require("signal.theme").load_raw()
  local src, mode = M.effective(raw)
  if not src or not U.exists(src) then return nil end
  if not MODES[mode] then mode = "fill" end
  local pal = palette
  if not pal then
    local ok, got = pcall(M.palette, raw)
    if ok then pal = got end
  end
  local bg = tostring((pal and pal.bg) or raw.bg or "#121315")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#121315" end
  local WP = require("signal.wallpapers")
  local display = WP.display_image(src, { mode = mode, bg = bg })
  if not display then return src end

  local sha = (WP.sha1(src) or "unknown"):sub(1, 12)
  local dir = S.HOME .. "/.signal-de-login-bg"
  U.mkdir(dir)
  os.execute("chmod 755 " .. U.shell_quote(dir) .. " 2>/dev/null")
  local base = display:match("([^/]+)$") or "display.jpg"
  local dest = string.format("%s/login-%s-%s", dir, sha, base)
  if U.exists(dest) and U.file_size(dest) > 0 then
    os.execute("chmod 644 " .. U.shell_quote(dest) .. " 2>/dev/null")
    return dest
  end
  local tmp = dest .. ".tmp"
  local ok = U.run("cp -f -- " .. U.shell_quote(display) .. " " ..
    U.shell_quote(tmp), { log = "/dev/null" })
  if ok and U.exists(tmp) then
    os.rename(tmp, dest)
    os.execute("chmod 644 " .. U.shell_quote(dest) .. " 2>/dev/null")
    if log then log("login wallpaper prepared from " .. src .. " (" .. mode .. ")") end
    return dest
  end
  return src
end

return M
