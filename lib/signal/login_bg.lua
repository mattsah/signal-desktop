-- Shared login background (ReGreet + lock screen): uses the desktop wallpaper
-- and scaling while "Use Desktop" is on, otherwise its own image + scaling.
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
    local lw, lh = Display.screen_logical_size()
    if lw and lh then w, h = lw, lh end
  end
  screen_cache = { at = now, w = w, h = h }
  return w, h
end

local prepare_cache = {}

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

-- Resolve Auto dark/light to the concrete appearance when callers pass raw
-- config (e.g. the lock screen), while a resolved theme table stays as-is.
local function effective_appearance(raw)
  local appearance = raw and raw.appearance
  if appearance ~= "light" and appearance ~= "dark" then
    local ok, t = pcall(require("signal.theme").load)
    if ok and t and (t.appearance == "light" or t.appearance == "dark") then
      appearance = t.appearance
    else
      appearance = "dark"
    end
  end
  return appearance
end

-- Compose the chosen login image to the current screen aspect with the chosen
-- scaling mode; cached under the source wallpaper's SHA-1 cache directory.
function M.prepare(raw, log)
  raw = raw or require("signal.theme").load_raw()
  local src, mode = M.effective(raw)
  if not src or not U.exists(src) then return nil end
  if not MODES[mode] then mode = "fill" end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return src end

  local appearance = effective_appearance(raw)
  local bg = tostring(raw.bg or "#121315")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#121315" end
  local sw, sh = screen_size()
  local out_w = math.max(640, math.floor(sw))
  local out_h = math.max(360, math.floor(sh))
  -- ReGreet runs as the _greetd user, which cannot traverse ~/.cache (mode 700).
  -- Keep the composed login background in a world-readable directory under HOME
  -- so the greeter can always load it, while the lock screen can read it too.
  local cache_key = table.concat({ tostring(src), mode, tostring(bg),
    tostring(out_w), tostring(out_h), appearance, "glass10" }, "|")
  local cached = prepare_cache[cache_key]
  if cached and U.exists(cached) and U.file_size(cached) > 0 then
    return cached
  end
  local WP = require("signal.wallpapers")
  local sha = (WP.sha1(src) or "unknown"):sub(1, 12)
  local dir = S.HOME .. "/.signal-de-login-bg"
  U.mkdir(dir)
  os.execute("chmod 755 " .. U.shell_quote(dir) .. " 2>/dev/null")
  local dest = string.format("%s/login-glass10-%s-%s-%dx%d-%s-%s.jpg", dir, sha, mode,
    out_w, out_h, bg:sub(2), appearance)
  if U.exists(dest) and U.file_size(dest) > 0 then
    os.execute("chmod 644 " .. U.shell_quote(dest) .. " 2>/dev/null")
    prepare_cache[cache_key] = dest
    return dest
  end

  local ops
  if mode == "fill" then
    ops = "-thumbnail '" .. out_w .. "x" .. out_h .. "^' -gravity center -extent " ..
      out_w .. "x" .. out_h
  elseif mode == "fit" then
    ops = "-resize '" .. out_w .. "x" .. out_h .. "' -gravity center -extent " ..
      out_w .. "x" .. out_h
  elseif mode == "stretch" then
    ops = "-resize '" .. out_w .. "x" .. out_h .. "!'"
  elseif mode == "center" then
    ops = "-gravity center -extent " .. out_w .. "x" .. out_h
  else
    ops = "-write mpr:loginbg +delete -size " .. out_w .. "x" .. out_h ..
      " tile:mpr:loginbg"
  end
  U.mkdir(S.CACHE)
  local token = tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
  local base_tmp = S.CACHE .. "/login-base-" .. token .. ".png"
  local shadow_tmp = S.CACHE .. "/login-shadow-" .. token .. ".png"
  local glass_tmp = S.CACHE .. "/login-glass-" .. token .. ".png"
  local final_tmp = dest .. ".tmp-" .. token .. ".jpg"
  local function cleanup()
    os.remove(base_tmp)
    os.remove(shadow_tmp)
    os.remove(glass_tmp)
    os.remove(final_tmp)
    os.remove(S.CACHE .. "/login-mask-" .. token .. ".png")
    os.remove(S.CACHE .. "/login-blur-" .. token .. ".png")
    os.remove(S.CACHE .. "/login-disc-" .. token .. ".png")
    os.remove(S.CACHE .. "/login-scrim-" .. token .. ".png")
  end

  -- 1. Compose the clean full-bleed background.
  local base_cmd = tool .. " " .. U.shell_quote(src) ..
    " -auto-orient -background " .. U.shell_quote(bg) .. " " .. ops ..
    " -alpha remove -alpha off " .. U.shell_quote(base_tmp) .. " 2>/dev/null"
  local ok = U.run(base_cmd, { log = "/dev/null" })
  if not ok or not U.exists(base_tmp) then
    cleanup()
    return src
  end

  -- 2. Frosted glass disc: a compact centered circle hugging the clock, date,
  -- user, password, and session controls. Keep the surrounding wallpaper clear;
  -- the disc uses a gentle blur and a 75% appearance-matched scrim so the
  -- background still shows through while the large clock stays readable.
  local disc_d = math.max(2, math.floor(math.min(out_w, out_h) * 0.495 + 0.5))
  local disc_x = math.floor((out_w - disc_d) / 2)
  local disc_y = math.floor((out_h - disc_d) / 2)
  local shadow_d = math.max(2, disc_d)
  local shadow_x = math.floor((out_w - shadow_d) / 2)
  local shadow_y = math.floor((out_h - shadow_d) / 2)
  local shadow_cmd = tool .. " -size " .. out_w .. "x" .. out_h ..
    " xc:none -fill 'rgba(0,0,0,0.38)' -draw " ..
    U.shell_quote("circle " .. (shadow_x + math.floor(shadow_d / 2)) .. "," ..
      (shadow_y + math.floor(shadow_d / 2)) .. " " ..
      (shadow_x + math.floor(shadow_d / 2)) .. "," ..
      (shadow_y + math.floor(shadow_d / 2) - math.floor(shadow_d / 2))) ..
    " -channel RGBA -blur 0x30 +channel " ..
    U.shell_quote(shadow_tmp) .. " 2>/dev/null"
  local radius = math.max(1, math.floor(disc_d / 2))
  local mask_tmp = S.CACHE .. "/login-mask-" .. token .. ".png"
  local blurred_tmp = S.CACHE .. "/login-blur-" .. token .. ".png"
  local glass_area_tmp = S.CACHE .. "/login-disc-" .. token .. ".png"
  local scrim_tmp = S.CACHE .. "/login-scrim-" .. token .. ".png"
  os.remove(mask_tmp); os.remove(blurred_tmp); os.remove(glass_area_tmp)
  os.remove(scrim_tmp)
  local mask_cmd = tool .. " -size " .. out_w .. "x" .. out_h ..
    " xc:black -fill white -draw " ..
    U.shell_quote("circle " .. (disc_x + radius) .. "," .. (disc_y + radius) ..
      " " .. (disc_x + radius) .. "," .. (disc_y + radius - radius)) ..
    " -evaluate multiply 0.75 " .. U.shell_quote(mask_tmp) .. " 2>/dev/null"
  local blur_cmd = tool .. " " .. U.shell_quote(base_tmp) ..
    " -blur 0x4 -modulate 100,82,100 -alpha set " ..
    U.shell_quote(blurred_tmp) .. " 2>/dev/null"
  local scrim_color = appearance == "light" and "white" or "black"
  local scrim_cmd = tool .. " -size " .. out_w .. "x" .. out_h ..
    " xc:" .. scrim_color .. " " .. U.shell_quote(mask_tmp) ..
    " -alpha off -compose copy_opacity -composite " ..
    U.shell_quote(scrim_tmp) .. " 2>/dev/null"
  local glass_cmd = tool .. " " .. U.shell_quote(blurred_tmp) .. " " ..
    U.shell_quote(scrim_tmp) .. " -compose over -composite " ..
    U.shell_quote(glass_area_tmp) .. " 2>/dev/null"
  local ok_mask = U.run(mask_cmd, { log = "/dev/null" })
  local ok_shadow = U.run(shadow_cmd, { log = "/dev/null" })
  local ok_blur = U.run(blur_cmd, { log = "/dev/null" })
  local ok_scrim = U.run(scrim_cmd, { log = "/dev/null" })
  local ok_glass = U.run(glass_cmd, { log = "/dev/null" })
  if not (ok_mask and ok_shadow and ok_blur and ok_scrim and ok_glass and
      U.exists(shadow_tmp) and U.exists(glass_area_tmp)) then
    cleanup()
    return src
  end

  -- 3. Composite shadow under the frosted disc, then write the final asset.
  local final_cmd = tool .. " " .. U.shell_quote(base_tmp) .. " " ..
    U.shell_quote(shadow_tmp) .. " -compose over -composite " ..
    U.shell_quote(glass_area_tmp) .. " -compose over -composite " ..
    "-alpha remove -alpha off -quality 90 " ..
    U.shell_quote(final_tmp) .. " 2>/dev/null"
  local ok_final = U.run(final_cmd, { log = "/dev/null" })
  if ok_final and U.exists(final_tmp) and U.file_size(final_tmp) > 0 then
    local renamed = os.rename(final_tmp, dest)
    cleanup()
    if renamed then
      os.execute("chmod 644 " .. U.shell_quote(dest) .. " 2>/dev/null")
      prepare_cache[cache_key] = dest
      if log then log("login background derived from " .. src .. " (" .. mode .. ")") end
      return dest
    end
    return src
  end
  cleanup()
  return src
end

return M
