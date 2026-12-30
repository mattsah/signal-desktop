-- Account avatar preparation for the lock screen (gtklock) and login screen
-- (ReGreet). The source of truth is ~/.face (replaced from Settings → Account
-- Avatar). Outputs are world-readable under ~/.signal-de-login-bg so the _greetd
-- login user can read them.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.THEME_NAME = "Signal-Login"
M.LOGIN_DIR = S.HOME .. "/.signal-de-login-bg"
M.ICON_DIR = M.LOGIN_DIR .. "/icons"
M.LOCK_CONFIG_DIR = M.LOGIN_DIR .. "/lock-config"
local MATERIAL_FONT = "/usr/share/fonts/truetype/material-design-icons-iconfont/MaterialIcons-Regular.ttf"

function M.theme_name()
  return M.THEME_NAME
end

function M.theme_data_dir()
  -- XDG_DATA_DIRS entries get `/icons` appended by GTK, so expose the parent
  -- directory (~/.signal-de-login-bg/icons/<theme>).
  return M.LOGIN_DIR
end

function M.lock_config_dir()
  return M.LOCK_CONFIG_DIR
end

-- Effective avatar source: ~/.face.
function M.effective()
  local face = S.HOME .. "/.face"
  if U.exists(face) then return face end
  return nil
end

local function quote(v) return U.shell_quote(v) end

-- Replace ~/.face with the chosen image (atomic copy).
function M.install(source)
  if not source or source == "" or not U.exists(source) then
    return false, "image not found"
  end
  U.mkdir(S.CACHE)
  local tmp = S.CACHE .. "/face.tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000))
  os.remove(tmp)
  local dest = S.HOME .. "/.face"
  local ok = U.run("cp -f " .. quote(source) .. " " .. quote(tmp) ..
    " && chmod 0644 " .. quote(tmp) .. " && mv -f " .. quote(tmp) .. " " ..
    quote(dest), { log = "/dev/null" })
  if not ok then
    os.remove(tmp)
    return false, "could not replace ~/.face"
  end
  local icon = S.HOME .. "/.face.icon"
  if not U.exists(icon) then
    U.run("ln -sfn .face " .. quote(icon), { log = "/dev/null" })
  end
  return true
end

local dirs_ready = false
local function ensure_dirs()
  if dirs_ready then return end
  local paths = {
    M.LOGIN_DIR,
    M.ICON_DIR,
    M.ICON_DIR .. "/" .. M.THEME_NAME,
    M.ICON_DIR .. "/" .. M.THEME_NAME .. "/apps",
    M.ICON_DIR .. "/" .. M.THEME_NAME .. "/apps/256x256",
    M.LOCK_CONFIG_DIR,
    M.LOCK_CONFIG_DIR .. "/gtk-3.0",
    M.LOCK_CONFIG_DIR .. "/glib-2.0",
    M.LOCK_CONFIG_DIR .. "/glib-2.0/settings",
  }
  local args = {}
  for _, p in ipairs(paths) do args[#args + 1] = quote(p) end
  U.run("install -d -m 755 " .. table.concat(args, " "), { log = "/dev/null" })
  dirs_ready = true
end

local function write_world(path, content)
  U.mkdir(path:match("^(.*)/[^/]+$"))
  if U.read(path) == content then return false end
  U.write(path, content)
  U.run("chmod 0644 " .. quote(path), { log = "/dev/null" })
  return true
end

local function image_tool()
  return U.which("magick") or U.which("convert")
end

local function circular_avatar(tool, src, out, size)
  if U.exists(out) then return true end
  U.mkdir(out:match("^(.*)/[^/]+$"))
  local half = math.floor(size / 2)
  local cmd = tool .. " " .. quote(src) ..
    " -auto-orient -resize " .. quote(size .. "x" .. size .. "^") ..
    " -gravity center -extent " .. quote(size .. "x" .. size) ..
    " \\( +clone -alpha extract -fill black -colorize 100 -fill white -draw " ..
    quote(string.format("circle %d,%d %d,0", half, half, half)) .. " \\)" ..
    " -alpha off -compose CopyOpacity -composite " .. quote(out) ..
    " 2>/dev/null"
  if U.run(cmd, { log = "/dev/null" }) and U.exists(out) then return true end
  -- Fallback: plain square resize if the mask step fails.
  local fallback = tool .. " " .. quote(src) .. " -auto-orient -resize " ..
    quote(size .. "x" .. size .. "^") .. " -gravity center -extent " ..
    quote(size .. "x" .. size) .. " " .. quote(out) .. " 2>/dev/null"
  return U.run(fallback, { log = "/dev/null" }) and U.exists(out)
end

local function clean_hex(value, fallback)
  local s = tostring(value or "")
  if s:match("^#%x%x%x%x%x%x$") then return s end
  return fallback
end

local function material_icon(tool, glyph, color, out, cache)
  if not U.exists(MATERIAL_FONT) then return false end
  local base = string.format("%s/glyph-%04x-%s.png", cache, glyph,
    color:gsub("[^%w]", ""))
  if not U.exists(base) then
    local char = utf8.char(glyph)
    local cmd = tool .. " -background none -fill " .. quote(color) ..
      " -font " .. quote(MATERIAL_FONT) .. " -pointsize 220 label:" ..
      quote(char) .. " -gravity center -extent 256x256 " .. quote(base) ..
      " 2>/dev/null"
    if not (U.run(cmd, { log = "/dev/null" }) and U.exists(base)) then
      return false
    end
  end
  local marker = cache .. string.format("/out-%04x-%s.map", glyph, color:gsub("[^%w]", ""))
  local expected = base .. "|" .. out
  if U.exists(out) and U.read(marker) == expected then return true end
  if U.run("install -m 0644 " .. quote(base) .. " " .. quote(out),
           { log = "/dev/null" }) then
    U.write(marker, expected)
    return true
  end
  return false
end

-- Prepare avatar outputs and the tiny Signal-Login Material glyph theme used
-- only by the lock/login screens. Desktop icons never use this theme.
function M.prepare(raw, log)
  raw = raw or require("signal.theme").load()
  ensure_dirs()
  local theme_dir = M.ICON_DIR .. "/" .. M.THEME_NAME
  write_world(theme_dir .. "/index.theme", string.format([[
[Icon Theme]
Name=%s
Comment=Signal login Material glyph override
Inherits=Adwaita,hicolor
Directories=apps/256x256

[apps/256x256]
Size=256
Context=Applications
MinSize=16
MaxSize=512
Type=Scalable
]], M.THEME_NAME))
  -- gtklock reads GTK settings from XDG_CONFIG_HOME; point it at the small
  -- Material-glyph theme and match ReGreet's font/dark preference so login and
  -- lock stay identical as the theme changes.
  local font = tostring(raw.font or "Source Sans Pro")
  local font_size = tonumber(raw.font_size) or 12
  local lock_font = font .. " " .. string.format("%g", font_size * 1.25)
  local prefer_dark = (raw.appearance == "light") and "0" or "1"
  write_world(M.LOCK_CONFIG_DIR .. "/gtk-3.0/settings.ini",
    "[Settings]\ngtk-application-prefer-dark-theme=" .. prefer_dark ..
    "\ngtk-font-name=" .. lock_font ..
    "\ngtk-icon-theme-name=" .. M.THEME_NAME ..
    "\ngtk-theme-name=Adwaita\n")
  write_world(M.LOCK_CONFIG_DIR .. "/glib-2.0/settings/keyfile",
    "[org/gnome/desktop/interface]\nicon-theme='" .. M.THEME_NAME .. "'\n")

  local tool = image_tool()
  local fg = clean_hex(raw and raw.fg, "#e8e4e3")
  local muted = clean_hex(raw and raw.muted, "#b2a49f")
  local apps_dir = theme_dir .. "/apps/256x256"
  local cache = S.CACHE .. "/avatar"
  U.mkdir(cache)
  if tool then
    -- Material Icons glyphs for login/lock UI controls.
    material_icon(tool, 0xe8f4, muted, apps_dir .. "/view-reveal-symbolic.png", cache)
    material_icon(tool, 0xe8f5, muted, apps_dir .. "/view-conceal-symbolic.png", cache)
    material_icon(tool, 0xf053, muted, apps_dir .. "/system-reboot-symbolic.png", cache)
    material_icon(tool, 0xe8ac, muted, apps_dir .. "/system-shutdown-symbolic.png", cache)
    material_icon(tool, 0xe5c8, muted, apps_dir .. "/go-next-symbolic.png", cache)
  end

  local icon_dest = apps_dir .. "/avatar-default-symbolic.png"
  if U.exists(M.LOGIN_DIR .. "/avatar-lock.png") then
    os.remove(M.LOGIN_DIR .. "/avatar-lock.png")
  end
  local src = M.effective()
  if not src then
    if tool then
      material_icon(tool, 0xe7fd, muted, icon_dest, cache)
    end
    return nil
  end
  if not tool then
    os.remove(icon_dest)
    return nil
  end
  local WP = require("signal.wallpapers")
  local sha = WP.sha1(src) or "current"
  local icon_cache = cache .. "/" .. sha .. "-256.png"
  local ok_icon = circular_avatar(tool, src, icon_cache, 256)
  if not ok_icon then
    os.remove(icon_dest)
    return nil
  end
  local marker = cache .. "/avatar-dest.map"
  local expected = sha .. "|" .. icon_dest
  if not (U.exists(icon_dest) and U.read(marker) == expected) then
    if not U.run("install -m 0644 " .. quote(icon_cache) .. " " .. quote(icon_dest),
                 { log = "/dev/null" }) then
      return nil
    end
    U.write(marker, expected)
  end
  if log then log("avatar ready: " .. src) end
  return {
    source = src,
    icon_path = icon_dest,
  }
end

function M.preview_path(raw)
  local res = M.prepare(raw)
  return res and res.icon_path or nil
end

return M
