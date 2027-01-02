-- Signal theme engine: ~/.config/signal-de/theme.conf (+ auto palette) -> user configs.
local S = require("signal")
local U = require("signal.util")
local Features = require("signal.features")
local ConfigLayout = require("signal.config_layout")
local DT = require("signal.datetime")
local ShellPrompt = require("signal.shell_prompt")

local M = {}

M.PRESETS = {
  ember   = "#e08a5b",
  moss    = "#8fb37a",
  glacier = "#7bb4d6",
  plum    = "#b58ad6",
}

M.DEFAULTS = {
  bg = "#141210", surface = "#1e1b18", surface_alt = "#2a2521",
  fg = "#ece6df", muted = "#9a9086", border = "#3a332d",
  accent = "#e08a5b", accent_fg = "#141210", urgent = "#d9534f",
  ansi0 = "#1c1a17", ansi1 = "#d9534f", ansi2 = "#8fb37a", ansi3 = "#e0b45b",
  ansi4 = "#7bb4d6", ansi5 = "#b58ad6", ansi6 = "#6fc3c0", ansi7 = "#d6cfc6",
  ansi8 = "#6b625a", ansi9 = "#ef6b62", ansi10 = "#a8cf8f", ansi11 = "#f2c879",
  ansi12 = "#95c9e8", ansi13 = "#cda6ea", ansi14 = "#8bd9d5", ansi15 = "#f5f0e8",
}

M.COLOR_INFO = {
  { key = "bg",          label = "Background",        group = "core" },
  { key = "surface",     label = "Surface",           group = "core" },
  { key = "surface_alt", label = "Raised surface",    group = "core" },
  { key = "fg",          label = "Foreground",        group = "core" },
  { key = "muted",       label = "Muted text",        group = "core" },
  { key = "border",      label = "Border",            group = "core" },
  { key = "accent",      label = "Accent",            group = "core" },
  { key = "accent_fg",   label = "Text on accent",    group = "core" },
  { key = "urgent",      label = "Urgent / error",    group = "core" },
  { key = "ansi0",  label = "ANSI black",         group = "ansi" },
  { key = "ansi1",  label = "ANSI red",           group = "ansi" },
  { key = "ansi2",  label = "ANSI green",         group = "ansi" },
  { key = "ansi3",  label = "ANSI yellow",        group = "ansi" },
  { key = "ansi4",  label = "ANSI blue",          group = "ansi" },
  { key = "ansi5",  label = "ANSI magenta",       group = "ansi" },
  { key = "ansi6",  label = "ANSI cyan",          group = "ansi" },
  { key = "ansi7",  label = "ANSI white",         group = "ansi" },
  { key = "ansi8",  label = "ANSI bright black",  group = "ansi" },
  { key = "ansi9",  label = "ANSI bright red",    group = "ansi" },
  { key = "ansi10", label = "ANSI bright green",  group = "ansi" },
  { key = "ansi11", label = "ANSI bright yellow", group = "ansi" },
  { key = "ansi12", label = "ANSI bright blue",   group = "ansi" },
  { key = "ansi13", label = "ANSI bright magenta",group = "ansi" },
  { key = "ansi14", label = "ANSI bright cyan",   group = "ansi" },
  { key = "ansi15", label = "ANSI bright white",  group = "ansi" },
}

M.COLOR_VARS = {}
for _, info in ipairs(M.COLOR_INFO) do M.COLOR_VARS[#M.COLOR_VARS + 1] = info.key end

local REQUIRED_TEXT = { "font", "bar_height", "bar_margin" }

function M.conf_path()
  local path = S.THEME_CONF
  if not U.exists(path) then
    local default = U.read(S.THEME_DEFAULT)
    if default then
      U.mkdir(S.USER_CONFIG)
      U.write(path, default)
    end
  end
  return path
end

local function parse_conf(path)
  local text, err = U.read(path)
  if not text then error("cannot read " .. path .. ": " .. tostring(err)) end
  local t, order = {}, {}
  local lineno = 0
  for line in (text .. "\n"):gmatch("(.-)\n") do
    lineno = lineno + 1
    local trimmed = line:match("^%s*(.-)%s*$")
    if trimmed ~= "" and not trimmed:match("^#") then
      local key, val = trimmed:match("^([%w_]+)%s*=%s*(.*)$")
      if not key then error(path .. ":" .. lineno .. ": expected key=value") end
      t[key] = val:match("^%s*(.-)%s*$")
      order[#order + 1] = key
    end
  end
  return t, order
end

local function validate_colors(t, path)
  for _, key in ipairs(M.COLOR_VARS) do
    if not t[key] or not t[key]:match("^#%x%x%x%x%x%x$") then
      error((path or "theme") .. ": " .. key .. " must be #RRGGBB, got " .. tostring(t[key]))
    end
  end
  for _, key in ipairs({ "win_opacity", "win_inactive_opacity", "niri_shadow_opacity" }) do
    local n = tonumber(t[key])
    if not n or n < 0 or n > 1 then
      error((path or "theme") .. ": " .. key .. " must be a number between 0 and 1")
    end
  end
  for _, spec in ipairs({
    { "niri_shadow_softness", 0, 1024 },
    { "niri_shadow_spread", -1024, 1024 },
    { "niri_shadow_offset_x", -1024, 1024 },
    { "niri_shadow_offset_y", -1024, 1024 },
  }) do
    local n = tonumber(t[spec[1]])
    if not n or n < spec[2] or n > spec[3] then
      error((path or "theme") .. ": " .. spec[1] .. " is out of range")
    end
  end
  for _, key in ipairs({ "font_size", "mono_size", "bar_height", "bar_margin",
                         "corner_radius", "spacing", "padding" }) do
    local n = tonumber(t[key])
    if not n or n < 0 then
      error((path or "theme") .. ": " .. key .. " must be a non-negative number")
    end
  end
end

-- In-process draft raw config used by Settings while a window is open. Pending
-- edits never touch theme.conf until Apply; external readers keep seeing the
-- last applied configuration.
local raw_override = nil

function M.set_raw_override(raw)
  if raw == nil then
    raw_override = nil
    return
  end
  local copy = {}
  for k, v in pairs(raw) do copy[k] = v end
  raw_override = copy
end

function M.clear_raw_override()
  raw_override = nil
end

-- Read the committed config/theme, bypassing any Settings draft overlay.
function M.load_raw_committed()
  local prev = raw_override
  raw_override = nil
  local ok, res = pcall(M.load_raw)
  raw_override = prev
  if not ok then error(res, 0) end
  return res
end

function M.load_committed(opts)
  local prev = raw_override
  raw_override = nil
  local ok, res, extra = pcall(M.load, opts)
  raw_override = prev
  if not ok then error(res, 0) end
  return res, extra
end

-- Raw config: non-color preferences + manual fallback colors.
function M.load_raw()
  if raw_override then
    local t = {}
    for k, v in pairs(raw_override) do t[k] = v end
    return t
  end
  local path = M.conf_path()
  local t = parse_conf(path)
  for key, val in pairs(M.DEFAULTS) do
    if not t[key] then t[key] = val end
  end
  -- Default text sizes: Interface 10 pt, Terminal 10 pt.
  if not t.font_size then t.font_size = "12" end
  t.mono_font = t.mono_font or "SauceCodePro Nerd Font Mono"
  t.mono_size = t.mono_size or "12"
  t.prompt_style = t.prompt_style or ShellPrompt.DEFAULT_STYLE
  if not (ShellPrompt.is_style(t.prompt_style) or t.prompt_style == "custom"
      or ShellPrompt.LEGACY_STYLES[t.prompt_style]) then
    error(path .. ": prompt_style must be one-line-light, one-line-heavy, " ..
      "two-line-light, two-line-heavy or custom")
  end
  t.prompt_style = ShellPrompt.normalize_style(t.prompt_style)
  -- Default window opacities match Signal's tuned values.
  t.win_opacity = t.win_opacity or "0.90"
  t.win_inactive_opacity = t.win_inactive_opacity or "0.65"
  -- Niri window drop shadow settings (rendered into theme.kdl).
  t.niri_shadow = t.niri_shadow or "on"
  if t.niri_shadow ~= "on" and t.niri_shadow ~= "off" then
    error(path .. ": niri_shadow must be 'on' or 'off'")
  end
  t.niri_shadow_softness = t.niri_shadow_softness or "24"
  t.niri_shadow_spread = t.niri_shadow_spread or "4"
  t.niri_shadow_offset_x = t.niri_shadow_offset_x or "0"
  t.niri_shadow_offset_y = t.niri_shadow_offset_y or "4"
  t.niri_shadow_opacity = t.niri_shadow_opacity or "0.40"
  -- Niri built-in animations.
  t.niri_animation_slowdown = t.niri_animation_slowdown or "1.5"
  if t.niri_animation_slowdown ~= "off" then
    local n = tonumber(t.niri_animation_slowdown)
    if not n or n < 0 or n > 10 then
      error(path .. ": niri_animation_slowdown must be 'off' or a number between 0 and 10")
    end
    t.niri_animation_slowdown = tostring(n)
  end
  t.niri_window_open_ms = t.niri_window_open_ms or "150"
  t.niri_window_close_ms = t.niri_window_close_ms or "150"
  t.niri_animation_stiffness = t.niri_animation_stiffness or "800"
  t.niri_workspace_stiffness = t.niri_workspace_stiffness or "1000"
  for _, key in ipairs({ "niri_window_open_ms", "niri_window_close_ms" }) do
    local n = tonumber(t[key])
    if not n or n < 0 or n > 2000 or n % 1 ~= 0 then
      error(path .. ": " .. key .. " must be an integer between 0 and 2000")
    end
    t[key] = tostring(math.floor(n))
  end
  for _, key in ipairs({ "niri_animation_stiffness", "niri_workspace_stiffness" }) do
    local n = tonumber(t[key])
    if not n or n < 100 or n > 3000 or n % 1 ~= 0 then
      error(path .. ": " .. key .. " must be an integer between 100 and 3000")
    end
    t[key] = tostring(math.floor(n))
  end
  local curves = {
    ["ease-out-quad"] = true, ["ease-out-cubic"] = true,
    ["ease-out-expo"] = true, linear = true,
  }
  for _, key in ipairs({ "niri_window_open_curve", "niri_window_close_curve" }) do
    t[key] = t[key] or (key:find("open") and "ease-out-expo" or "ease-out-quad")
    if not curves[t[key]] then
      error(path .. ": " .. key .. " must be ease-out-quad, ease-out-cubic, ease-out-expo or linear")
    end
  end
  -- Three layout settings: rounding (corner_radius), spacing (window gaps),
  -- padding (terminal content padding + status bar padding).
  t.corner_radius = t.corner_radius or t.bar_radius or "5"
  t.spacing = t.spacing or t.gaps or "10"
  t.padding = t.padding or t.window_padding or t.bar_padding or "10"
  t.focus_model = t.focus_model or "follow"
  if t.focus_model ~= "follow" and t.focus_model ~= "click" then
    error(path .. ": focus_model must be 'follow' or 'click'")
  end
  t.focus_browser_on_open = t.focus_browser_on_open or "on"
  if t.focus_browser_on_open ~= "on" and t.focus_browser_on_open ~= "off" then
    error(path .. ": focus_browser_on_open must be 'on' or 'off'")
  end
  t.time_format = t.time_format or "24h"
  if t.time_format ~= "24h" and t.time_format ~= "12h" then
    error(path .. ": time_format must be '24h' or '12h'")
  end
  t.date_format = t.date_format or "month_day"
  if t.date_format ~= "month_day" and t.date_format ~= "day_month" then
    error(path .. ": date_format must be 'month_day' or 'day_month'")
  end
  t.week_start = t.week_start or "monday"
  if t.week_start ~= "monday" and t.week_start ~= "sunday" then
    error(path .. ": week_start must be 'monday' or 'sunday'")
  end
  -- Hotkey overlay tuning (scrim uses the active palette background).
  t.overlay_scrim = t.overlay_scrim or "0.80"
  t.overlay_helper_hold_ms = t.overlay_helper_hold_ms or "1250"
  t.overlay_tap_max_ms = t.overlay_tap_max_ms or "350"
  t.overlay_helper_word_anim_ms = t.overlay_helper_word_anim_ms or "180"
  t.overlay_helper_list_anim_ms = t.overlay_helper_list_anim_ms or "150"
  t.overlay_helper_chord_scale = t.overlay_helper_chord_scale or "2.6"
  t.overlay_helper_text_scale = t.overlay_helper_text_scale or "1.16"
  for _, spec in ipairs({
    { "overlay_scrim", 0, 1 },
    { "overlay_helper_hold_ms", 0, 5000 },
    { "overlay_tap_max_ms", 0, 5000 },
    { "overlay_helper_word_anim_ms", 0, 2000 },
    { "overlay_helper_list_anim_ms", 0, 2000 },
    { "overlay_helper_chord_scale", 1, 10 },
    { "overlay_helper_text_scale", 1, 10 },
  }) do
    local n = tonumber(t[spec[1]])
    if not n or n < spec[2] or n > spec[3] then
      error(path .. ": " .. spec[1] .. " must be between " .. spec[2] .. " and " .. spec[3])
    end
  end
  -- Back-compat aliases for templates and older callers.
  t.gaps = t.spacing
  t.window_padding = t.padding
  t.bar_padding = t.padding
  for _, key in ipairs(REQUIRED_TEXT) do
    if not t[key] or t[key] == "" then error(path .. ": missing key " .. key) end
  end
  t.theme_mode = t.theme_mode or "auto"
  if t.theme_mode ~= "auto" and t.theme_mode ~= "manual" then
    error(path .. ": theme_mode must be 'auto' or 'manual'")
  end
  t.appearance = t.appearance or "auto"
  if t.appearance ~= "auto" and t.appearance ~= "dark" and t.appearance ~= "light" then
    error(path .. ": appearance must be 'auto', 'dark' or 'light'")
  end
  local pv = require("signal.autotheme").validate_variant(t.palette_variant)
  if not pv then
    error(path .. ": palette_variant must be default, inverted or complementary")
  end
  t.palette_variant = pv
  t.name = t.name or (t.theme_mode == "auto" and "auto" or "custom")
  -- Desktop icon theme: Signal is the bundled default; any installed theme
  -- name can be set explicitly in theme.conf or Settings.
  t.icon_theme = t.icon_theme or "signal"
  t.wallpaper = t.wallpaper or ""
  -- Shared login background (ReGreet + lock screen). Migrate older separate
  -- greeter/lock keys if present.
  if t.login_use_desktop == nil then
    local old_custom = (t.greeter_wallpaper and t.greeter_wallpaper ~= "") or
      (t.lock_wallpaper and t.lock_wallpaper ~= "")
    t.login_use_desktop = old_custom and "0" or "1"
  end
  t.login_wallpaper = t.login_wallpaper or t.greeter_wallpaper or t.lock_wallpaper or ""
  t.login_wallpaper_mode = t.login_wallpaper_mode or "fill"
  t.wallpaper_mode = t.wallpaper_mode or "fill"
  -- Idle lock/display/suspend timers (seconds, 0 = disabled) and fade duration.
  t.lock_timeout = t.lock_timeout or "300"
  t.dim_timeout = t.dim_timeout or "0"
  t.dim_brightness = t.dim_brightness or "30"
  t.screen_off_timeout = t.screen_off_timeout or "600"
  t.suspend_timeout = t.suspend_timeout or "900"
  t.lock_before_suspend = t.lock_before_suspend or "on"
  if t.lock_before_suspend ~= "on" and t.lock_before_suspend ~= "off" then
    error(path .. ": lock_before_suspend must be 'on' or 'off'")
  end
  t.lock_fade_ms = t.lock_fade_ms or "2000"
  for _, spec in ipairs({
    { "lock_timeout", 0, 604800 },
    { "dim_timeout", 0, 604800 },
    { "dim_brightness", 1, 100 },
    { "screen_off_timeout", 0, 604800 },
    { "suspend_timeout", 0, 604800 },
    { "lock_fade_ms", 0, 10000 },
  }) do
    local n = tonumber(t[spec[1]])
    if not n or n < spec[2] or n > spec[3] or n % 1 ~= 0 then
      error(path .. ": " .. spec[1] .. " must be an integer between " ..
        spec[2] .. " and " .. spec[3])
    end
    t[spec[1]] = tostring(math.floor(n))
  end
  -- Desktop notification preferences.
  t.notifications_calendar = t.notifications_calendar or "on"
  t.notifications_battery = t.notifications_battery or "on"
  t.notifications_battery_full = t.notifications_battery_full or "on"
  t.notifications_filesystem = t.notifications_filesystem or "on"
  t.notifications_memory = t.notifications_memory or "on"
  t.notifications_thermal = t.notifications_thermal or "on"
  t.notifications_updates = t.notifications_updates or "on"
  t.notifications_reboot = t.notifications_reboot or "on"
  t.notifications_build = t.notifications_build or "on"
  for _, key in ipairs({ "notifications_calendar", "notifications_battery",
                         "notifications_battery_full", "notifications_filesystem",
                         "notifications_memory", "notifications_thermal",
                         "notifications_updates", "notifications_reboot",
                         "notifications_build" }) do
    if t[key] ~= "on" and t[key] ~= "off" then
      error(path .. ": " .. key .. " must be 'on' or 'off'")
    end
  end
  t.notifications_calendar_lead = t.notifications_calendar_lead or "15"
  t.notifications_battery_threshold = t.notifications_battery_threshold or "20"
  t.notifications_filesystem_threshold = t.notifications_filesystem_threshold or "90"
  t.notifications_filesystem_inode_threshold =
    t.notifications_filesystem_inode_threshold or "90"
  t.notifications_memory_threshold = t.notifications_memory_threshold or "90"
  t.notifications_thermal_threshold = t.notifications_thermal_threshold or "90"
  for _, spec in ipairs({
    { "notifications_calendar_lead", 1, 1440 },
    { "notifications_battery_threshold", 1, 100 },
    { "notifications_filesystem_threshold", 1, 100 },
    { "notifications_filesystem_inode_threshold", 1, 100 },
    { "notifications_memory_threshold", 1, 100 },
    { "notifications_thermal_threshold", 30, 120 },
  }) do
    local n = tonumber(t[spec[1]])
    if not n or n < spec[2] or n > spec[3] or n % 1 ~= 0 then
      error(path .. ": " .. spec[1] .. " must be an integer between " ..
        spec[2] .. " and " .. spec[3])
    end
    t[spec[1]] = tostring(math.floor(n))
  end
  t.display_outputs = t.display_outputs or "{}"
  local ok_disp, disp = pcall(function() return require("signal.json").decode(t.display_outputs) end)
  if not ok_disp or type(disp) ~= "table" then
    error(path .. ": display_outputs must be a JSON object")
  end
  t.display_reset_on_resume = t.display_reset_on_resume or "off"
  if t.display_reset_on_resume ~= "off" and t.display_reset_on_resume ~= "on" then
    error(path .. ": display_reset_on_resume must be 'on' or 'off'")
  end
  validate_colors(t, path)
  return t
end

-- Effective theme: Auto palette mode derives colors from the wallpaper; Mode
-- Auto additionally resolves dark/light from the wallpaper's overall brightness.
-- opts.preview resolves the palette without writing theme.auto.conf so Settings
-- can preview pending Mode/Variant changes while the live desktop theme stays
-- untouched until Apply.
function M.load(opts)
  opts = opts or {}
  local t = M.load_raw()
  t.appearance_mode = t.appearance or "auto"
  if t.theme_mode == "auto" or t.appearance == "auto" then
    local Auto = require("signal.autotheme")
    local auto, err
    if opts.preview then
      local wp = require("signal.wallpaper").expand(t.wallpaper)
      auto, err = Auto.palette(wp, t.appearance or "auto", t.palette_variant)
    else
      auto, err = Auto.ensure(t)
    end
    if auto then
      if t.theme_mode == "auto" then
        for _, key in ipairs(M.COLOR_VARS) do
          if auto[key] then t[key] = auto[key] end
        end
        t.name = "auto"
      end
      if t.appearance == "auto" then
        t.appearance = auto.appearance or "dark"
      end
    else
      t.auto_error = err
      if t.appearance == "auto" then t.appearance = "dark" end
    end
  end
  t.is_dark = t.appearance ~= "light"
  validate_colors(t, M.conf_path())
  -- Generated themes and manual accents must keep accent-button text readable
  -- even if the stored accent_fg is stale or was chosen for another accent.
  local Auto = require("signal.autotheme")
  if Auto.contrast(t.accent_fg, t.accent) < 4.5 then
    t.accent_fg = Auto.accent_foreground(t.accent, t.appearance)
  end
  return t
end

local function with_alpha(hex, alpha)
  return hex .. alpha
end

local function xml_escape(text)
  local s = tostring(text or "")
  s = s:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
  s = s:gsub('"', "&quot;"):gsub("'", "&apos;")
  return s
end

local identity_cache
function M.reset_identity_cache()
  identity_cache = nil
end

local function login_identity()
  if identity_cache then return identity_cache end
  local user = os.getenv("USER")
  if not user or user == "" then
    local _, _, out = U.run("id -un 2>/dev/null", { log = "/dev/null" })
    user = (out or ""):match("^%s*(.-)%s*$")
  end
  if not user or user == "" then user = "user" end
  local full = user
  local p = io.popen("getent passwd " .. U.shell_quote(user) .. " 2>/dev/null")
  if p then
    local line = p:read("*l")
    p:close()
    if line then
      local gecos = line:match("^[^:]*:[^:]*:[^:]*:[^:]*:([^:]*)")
      if gecos and gecos ~= "" then
        local name = gecos:match("^([^,]*)")
        if name and name ~= "" then full = name end
      end
    end
  end
  identity_cache = { user = user, full = full }
  return identity_cache
end

local function css_rgba(hex, alpha_hex)
  local r = tonumber(hex:sub(2, 3), 16)
  local g = tonumber(hex:sub(4, 5), 16)
  local b = tonumber(hex:sub(6, 7), 16)
  local a = tonumber(alpha_hex or "ff", 16) / 255
  return string.format("rgba(%d, %d, %d, %.3f)", r, g, b, a)
end

local function fuzzel_color(hex, alpha)
  return hex:gsub("^#", "") .. (alpha or "ff")
end

local function icon_theme_for(t)
  local name = tostring(t.icon_theme or "signal"):match("^%s*(.-)%s*$")
  local key = (name or ""):lower()
  local light = t.appearance == "light"
  -- Signal is the default; legacy names from removed bundled themes also map
  -- to Signal so old configs stay valid.
  if key == "signal" or key == "signal-candy"
     or key == "" or key == "auto" or key == "papirus"
     or key == "tela" or key == "tela-circle" or key == "tela_circle"
     or key == "candy" or key == "candy-icons" then
    local dyn = require("signal.icon_theme_dynamic").installed_name(t)
    if dyn then return dyn end
    return light and "Signal-Candy-Light" or "Signal-Candy-Dark"
  end
  return name
end

function M.icon_theme_name(t)
  return icon_theme_for(t or M.load())
end

local function format_num(n)
  n = tonumber(n) or 0
  if math.abs(n - math.floor(n + 0.5)) < 0.001 then
    return tostring(math.floor(n + 0.5))
  end
  return string.format("%.2f", n)
end

function M.mapping(t, lock_palette)
  local m = {}
  for k, v in pairs(t) do m[k] = v end
  -- Layout-derived values. Waybar modules carry Spacing on both horizontal
  -- sides, so adjacent modules are two spacings apart; the bar edge padding
  -- compensates so the outer content starts at Padding.
  local spacing_num = tonumber(t.spacing) or 10
  local padding_num = tonumber(t.padding) or 10
  local font_size_num = tonumber(t.font_size) or 12
  -- fractional scale is retained only for visual thickness (scrollbars and
  -- slider troughs); every layout gap/margin uses full Spacing/Padding units.
  m.spacing_half = format_num(spacing_num / 2)
  m.spacing_double = format_num(spacing_num * 2)
  -- Screen-edge gap and inter-button gaps are CSS margins on modules
  -- (Waybar ignores horizontal padding on its root window). Hover boxes wrap
  -- only the module padding and never include these margins/gaps.
  m.waybar_edge_padding = "0"
  -- Pango rise (1024 units per logical px) that optically centers Material
  -- Icons glyphs against Source Sans Pro text; scales with the interface font.
  local font_px = font_size_num * 96 / 72
  m.waybar_icon_rise = tostring(-math.floor(font_px * 0.225 * 1024 + 0.5))
  -- Zero-width interface-font run keeps standalone icon labels on the same
  -- Pango line-box metrics as icon+text labels, so all bar icons share one
  -- vertical optical center regardless of glyph ink size.
  m.waybar_icon_ref = string.format(
    '<span font_family=\\"%s\\" foreground=\\"#00000000\\">\u{200b}</span>', t.font)
  -- Base Padding is shared with Niri/terminals/external tools. Signal-drawn
  -- windows/cards use 2x Padding; buttons/controls/rows use 1.5x Padding.
  m.window_padding = format_num(padding_num * 2)
  m.button_padding = format_num(padding_num * 1.5)
  -- Mako notification inner padding matches button/row controls (1.5x padding).
  m.mako_padding = format_num(padding_num * 1.5)
  -- Buttons/inputs are wide but compact vertically: half the 1.5x button pad.
  m.button_padding_half = format_num(math.floor(padding_num * 0.75 + 0.5))
  m.scrollbar_thickness = format_num(math.max(2, math.floor(spacing_num / 4 + 0.5)))
  m.scroll_track_rgba = css_rgba(t.border, "59")
  m.scroll_thumb_rgba = css_rgba(t.accent, "d9")
  -- GTK titlebar geometry scaled from the UI font, Padding and Spacing:
  -- an icon-sized circle with generous padding around it (GTK4-style).
  local tb_icon = math.max(16, font_size_num * 2)
  local tb_pad = math.max(3, math.floor(padding_num * 0.4 + 0.5))
  local tb_size = tb_icon + 2 * tb_pad
  m.titlebutton_min = format_num(tb_icon)
  m.titlebutton_pad = format_num(tb_pad)
  m.titlebutton_size = format_num(tb_size)
  m.titlebar_height = format_num(tb_size + 2 * padding_num)
  -- Menus/search overlays use 1.25x the interface font size (larger than
  -- standard text but less oversized than the old 1.5x). Fuzzel's line-height
  -- is interpreted as points, while horizontal-pad is scaled by the output
  -- scale and the selection background is inset by 1/3 of it; size both from
  -- the same scaled font so vertical and horizontal padding match.
  local fuzzel_font_size = font_size_num * 1.25
  local font_px = fuzzel_font_size * 96 / 72
  m.fuzzel_font_size = format_num(fuzzel_font_size)
  m.fuzzel_line_height = tostring(math.floor(font_px + padding_num + 0.5))
  m.fuzzel_h_pad = tostring(math.floor(padding_num * 2 + fuzzel_font_size * 2 / 3 + 0.5))
  -- Fuzzel's terminal= needs a terminal wrapper that runs Terminal=true apps
  -- in the default terminal chosen in Settings.
  m.signal_launch = S.LOCAL_BIN .. "/signal-de-launch"
  -- Date & Time preferences rendered into Waybar/ReGreet/lock templates.
  m.clock_time_pattern = DT.time_pattern(t)
  m.clock_date_short = DT.date_short(t)
  m.clock_date_long = DT.date_long(t)
  m.clock_date_tooltip = DT.date_tooltip(t)
  -- foot requires bare RRGGBB colors without a leading '#'.
  for _, key in ipairs(M.COLOR_VARS) do
    m[key .. "_raw"] = tostring(t[key]):gsub("^#", "")
  end
  m.bg_alpha          = with_alpha(t.bg, "e8")
  m.surface_alpha     = with_alpha(t.surface, "ee")
  m.surface_alt_alpha = with_alpha(t.surface_alt, "f0")
  m.border_alpha      = with_alpha(t.border, "cc")
  m.fg_alpha          = with_alpha(t.fg, "ff")
  m.muted_alpha       = with_alpha(t.muted, "ff")
  m.accent_alpha      = with_alpha(t.accent, "ff")
  m.urgent_alpha      = with_alpha(t.urgent, "ff")
  -- GTK3/Waybar CSS does not understand #RRGGBBAA colors.
  m.bg_rgba           = css_rgba(t.bg, "ff")
  m.surface_rgba      = css_rgba(t.surface, "ee")
  m.surface_alt_rgba  = css_rgba(t.surface_alt, "f0")
  m.border_rgba       = css_rgba(t.border, "cc")
  m.fg_rgba           = css_rgba(t.fg, "ff")
  m.muted_rgba        = css_rgba(t.muted, "ff")
  m.accent_rgba       = css_rgba(t.accent, "ff")
  m.urgent_rgba       = css_rgba(t.urgent, "ff")
  -- Full-width Waybar background: themed bg with subtle transparency.
  m.bar_bg_rgba       = css_rgba(t.bg, "e0")
  m.fz_bg             = fuzzel_color(t.bg, "ee")
  m.fz_surface        = fuzzel_color(t.surface, "ff")
  m.fz_fg             = fuzzel_color(t.fg, "ff")
  m.fz_muted          = fuzzel_color(t.muted, "ff")
  m.fz_accent         = fuzzel_color(t.accent, "ff")
  m.fz_accent_fg      = fuzzel_color(t.accent_fg, "ff")
  m.fz_border         = fuzzel_color(t.border, "ff")
  m.fz_urgent         = fuzzel_color(t.urgent, "ff")
  -- Shell prompt (Starship) formatting and palette styles.
  for k, v in pairs(ShellPrompt.starship_vars(t)) do
    m[k] = v
  end
  m.prefer_dark       = (t.appearance ~= "light") and "1" or "0"
  m.gtk_color_scheme  = (t.appearance ~= "light") and "prefer-dark" or "default"
  m.firefox_scheme    = (t.appearance ~= "light") and "dark" or "light"
  local icon_theme = icon_theme_for(t)
  m.icon_theme = icon_theme
  -- Mako notification icons: search the active Signal/custom icon theme
  -- first (it carries aliases for installed desktop apps), then user and
  -- system hicolor/Adwaita trees so locally installed apps resolve too.
  local icon_paths, seen_icon_paths = {}, {}
  local function add_icon_path(path)
    if path and path ~= "" and not seen_icon_paths[path] then
      seen_icon_paths[path] = true
      icon_paths[#icon_paths + 1] = path
    end
  end
  add_icon_path(S.HOME .. "/.local/share/icons/" .. icon_theme)
  add_icon_path("/usr/share/icons/" .. icon_theme)
  add_icon_path(S.HOME .. "/.local/share/icons/hicolor")
  add_icon_path(S.HOME .. "/.local/share/icons/Adwaita")
  add_icon_path("/usr/share/icons/hicolor")
  add_icon_path("/usr/share/icons/Adwaita")
  add_icon_path(S.HOME .. "/.local/share/pixmaps")
  add_icon_path("/usr/share/pixmaps")
  m.mako_icon_path = table.concat(icon_paths, ":")
  m.notification_timeout = tostring(tonumber(t.notifications_timeout) or 0)
  -- Notifications match the right-anchored dropdown panels: same width, shown
  -- only on the primary output, and positioned below the Waybar strip.
  do
    local UI = require("signal.ui")
    local Display = require("signal.display")
    local primary = Display.primary_output(t)
    local pw = primary and Display.logical_size(primary) or nil
    m.mako_width = tostring(UI.dropdown_width(font_size_num, pw or 1920))
    m.mako_output = primary and primary.name and primary.name ~= "" and primary.name or ""
    -- Mako's outer-margin is the gap between the notification list and the
    -- screen edge (top, horizontal, bottom); margin adds to it. Give the
    -- bottom edge the extra spacing (so it clears the screen edge) while the
    -- sides keep just the per-notification margin.
    m.mako_outer_margin = "0,0," .. tostring(tonumber(t.spacing) or 10)
  end
  local LoginBg = require("signal.login_bg")
  local lock_theme = lock_palette or t
  local greeter_wp = LoginBg.prepare(t, nil, lock_theme) or ""
  if greeter_wp == "" then
    greeter_wp = require("signal.wallpaper").expand(t.wallpaper) or tostring(t.wallpaper or "")
  end
  m.greeter_wallpaper = greeter_wp:gsub("\\", "\\\\"):gsub('"', '\\"')
  m.login_fit = LoginBg.login_fit(t)
  -- Login/lock disc + clock geometry: one shared scale so the greeter and the
  -- lock screen stay pixel-identical and the clock always fits the disc.
  local geo = LoginBg.screen_geometry()
  m.login_disc_px = tostring(geo.disc)
  m.login_disc_radius_px = tostring(geo.radius)
  m.login_clock_px = tostring(geo.clock)
  m.login_date_px = tostring(geo.date)
  local greeter_appearance = lock_theme.appearance
  m.greeter_prefer_dark = (greeter_appearance ~= "light") and "true" or "false"
  m.greeter_font_size = format_num(font_size_num * 1.25)
  local ident = login_identity()
  m.login_username = ident.user
  m.login_display_name = ident.full
  m.login_username_xml = xml_escape(ident.user)
  m.login_display_name_xml = xml_escape(ident.full)
  local Avatar = require("signal.avatar")
  Avatar.prepare(t)
  m.login_avatar_xml = '<property name="icon-name">avatar-default-symbolic</property>'
  m.login_icon_theme = Avatar.theme_name()
  m.login_icon_data_dir = Avatar.theme_data_dir()
  -- Greeter Niri runs its own compositor without ~/.config/niri/outputs.kdl;
  -- give it the same output scale/mode so the login screen uses the same
  -- logical resolution and CSS pixel size as the lock screen and session.
  m.greeter_outputs_kdl = require("signal.display").render_greeter_blocks(t) or ""
  -- Waybar renders on the primary output only when several outputs are enabled
  -- (single-output and mirrored setups keep the bar on every output).
  local Display = require("signal.display")
  local enabled_outputs = Display.enabled_outputs(t)
  m.waybar_output = ""
  if #enabled_outputs > 1 then
    local primary = Display.primary_output(t) or enabled_outputs[1]
    if primary and primary.name and primary.name ~= "" then
      m.waybar_output = '  "output": ["' .. primary.name:gsub('"', '\\"') .. '"],'
    end
  end
  m.focus_follows_mouse = (t.focus_model ~= "click") and "    focus-follows-mouse"
    or "    // click-to-focus: focus-follows-mouse disabled"
  return m
end

local function write_if_changed(path, content)
  if U.read(path) == content then return false end
  local dir = path:match("^(.*)/[^/]+$")
  if dir then U.mkdir(dir) end
  -- Write atomically via a sibling temp + rename so file-watchers (Manuscript,
  -- Flectar, terminals) never read a truncated/partial generated config.
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
  local ok = U.write(tmp, content)
  if ok and os.rename(tmp, path) then return true end
  if U.exists(tmp) then os.remove(tmp) end
  assert(U.write(path, content))
  return true
end

function M.render_niri(t, out)
  local niri_bin = require("signal.deps").NIRI_BIN
  local extended = U.run("grep -aq signal-hotkey-overlay-theme " ..
    U.shell_quote(niri_bin) .. " 2>/dev/null", { log = "/dev/null" })
  local completions = U.exists(niri_bin) and
    U.run("grep -aq signal-hotkey-overlay-completions " ..
      U.shell_quote(niri_bin) .. " 2>/dev/null", { log = "/dev/null" })
  local themed_v2 = U.exists(niri_bin) and
    U.run("grep -aq signal-hotkey-overlay-theme-v2 " ..
      U.shell_quote(niri_bin) .. " 2>/dev/null", { log = "/dev/null" })
  local hotkey
  if completions then
    -- Niri's patched hotkey overlays interpret font-size as pixels, while
    -- theme.conf stores the same point size used by GTK/Waybar/Fuzzel/Mako.
    local hk_px = tonumber(t.font_size) * 96 / 72
    local base_padding = tonumber(t.padding) or 10
    local base_spacing = tonumber(t.spacing) or 10
    local scrim_alpha = string.format("%02x",
      math.floor(tonumber(t.overlay_scrim) * 255 + 0.5))
    local helper_extra = ""
    if themed_v2 then
      helper_extra = "\n" .. string.format([[
    helper-hold-delay-ms %.0f
    tap-max-ms %.0f
    helper-word-anim-ms %.0f
    helper-list-anim-ms %.0f
    helper-chord-scale %.2f
    helper-text-scale %.2f]],
        tonumber(t.overlay_helper_hold_ms), tonumber(t.overlay_tap_max_ms),
        tonumber(t.overlay_helper_word_anim_ms),
        tonumber(t.overlay_helper_list_anim_ms),
        tonumber(t.overlay_helper_chord_scale), tonumber(t.overlay_helper_text_scale))
    end
    hotkey = string.format([[hotkey-overlay {
    skip-at-startup
    hide-not-bound
    corner-radius %s
    font "%s"
    mono-font "%s"
    font-size %.2f
    padding %.2f
    spacing %.2f
    surface-color "%s"
    key-color "%s"
    text-color "%s"
    muted-color "%s"
    scrim-color "%s"%s
}
]], t.corner_radius, t.font, t.mono_font, hk_px,
      base_padding, base_spacing,
      css_rgba(t.surface, "f2"), css_rgba(t.surface_alt, "ff"),
      t.fg, t.muted, css_rgba(t.bg, scrim_alpha), helper_extra)
  elseif extended then
    -- Older patched Niri binary: keep the legacy hotkey-overlay schema so
    -- live config validation/reload continues to work until the next login.
    local hk_px = tonumber(t.font_size) * 96 / 72
    hotkey = string.format([[hotkey-overlay {
    skip-at-startup
    hide-not-bound
    corner-radius %s
    font "%s"
    mono-font "%s"
    font-size %.2f
}
]], t.corner_radius, t.font, t.mono_font, hk_px)
  else
    hotkey = "hotkey-overlay {\n    skip-at-startup\n    hide-not-bound\n}\n"
  end
  local shadow_alpha = math.floor(
    math.max(0, math.min(1, tonumber(t.niri_shadow_opacity) or 0.40)) * 255 + 0.5)
  local shadow = string.format([[    // Window drop shadow (Settings → Windows).
    shadow {
        %s
        softness %s
        spread %s
        offset x=%s y=%s
        color "#000000%02x"
    }]], t.niri_shadow == "off" and "off" or "on",
    t.niri_shadow_softness, t.niri_shadow_spread,
    t.niri_shadow_offset_x, t.niri_shadow_offset_y, shadow_alpha)
  local slowdown = t.niri_animation_slowdown == "off" and "    off"
    or ("    slowdown " .. tostring(t.niri_animation_slowdown))
  local animations = string.format([[animations {
    // Settings → Windows.
%s
    workspace-switch {
        spring damping-ratio=1.0 stiffness=%s epsilon=0.0001
    }
    window-open {
        duration-ms %s
        curve "%s"
    }
    window-close {
        duration-ms %s
        curve "%s"
    }
    horizontal-view-movement {
        spring damping-ratio=1.0 stiffness=%s epsilon=0.0001
    }
    window-movement {
        spring damping-ratio=1.0 stiffness=%s epsilon=0.0001
    }
    window-resize {
        spring damping-ratio=1.0 stiffness=%s epsilon=0.0001
    }
    overview-open-close {
        spring damping-ratio=1.0 stiffness=%s epsilon=0.0001
    }
}
]], slowdown, t.niri_workspace_stiffness, t.niri_window_open_ms,
    t.niri_window_open_curve, t.niri_window_close_ms,
    t.niri_window_close_curve, t.niri_animation_stiffness,
    t.niri_animation_stiffness, t.niri_animation_stiffness,
    t.niri_animation_stiffness)
  local content = string.format([[
// Generated by signal-de-theme from the Signal theme config. Do not edit by hand.
layout {
    background-color "%s"
    gaps %s
    // One consistent 1px border everywhere: windows, menus, notifications, bars.
    focus-ring {
        off
    }
    border {
        width 1
        active-color "%s"
        inactive-color "%s"
        urgent-color "%s"
    }
%s
}

// Match the shortcut helper glass: 2-pass offset 2.0, no noise or saturation
// shift. Used by Niri's central blur-mask overlay (power menu, wallpaper
// selector and Super-hold shortcut helper).
blur {
    passes 2
    offset 2.0
    noise 0
    saturation 1.0
}

%s
%s
// Rounded windows matching menus, notifications and controls.
window-rule {
    geometry-corner-radius %s
    clip-to-geometry true
}

// Subtle window transparency: inactive windows are more transparent.
window-rule {
    opacity %s
    draw-border-with-background false
}

window-rule {
    match is-active=false
    opacity %s
}
]], t.bg, t.spacing, t.accent, t.border, t.urgent, shadow, hotkey, animations,
    t.corner_radius, t.win_opacity, t.win_inactive_opacity)
  write_if_changed(out, content)
end

-- Template sources stay in the read-only source tree; rendered configs always
-- target user-owned XDG config locations.
local C = S.CONFIG_HOME
local TEMPLATES = {
  { "config/niri/config.kdl.tmpl",           C .. "/niri/config.kdl",                  "config/niri/config.kdl" },
  { "config/waybar/config.jsonc.tmpl",       C .. "/waybar/signal-de/config.jsonc",    "config/waybar/config.jsonc" },
  { "config/waybar/style.css.tmpl",          C .. "/waybar/signal-de/style.css",       "config/waybar/style.css" },
  { "config/fuzzel/fuzzel.ini.tmpl",         C .. "/fuzzel/signal-de/fuzzel.ini",      "config/fuzzel/fuzzel.ini" },
  { "config/mako/config.tmpl",               C .. "/mako/signal-de/config",            "config/mako/config" },
  { "config/greetd/regreet.toml.tmpl",       S.GREETD_DIR .. "/regreet.toml",          "config/greetd/regreet.toml" },
  { "config/greetd/regreet.css.tmpl",        S.GREETD_DIR .. "/regreet.css",           "config/greetd/regreet.css" },
  { "config/greetd/niri.kdl.tmpl",           S.GREETD_DIR .. "/niri.kdl",              "config/greetd/niri.kdl" },
  { "config/greetd/gtkgreet.css.tmpl",       S.GREETD_DIR .. "/gtkgreet.css",          "config/greetd/gtkgreet.css" },
  { "config/gtklock/layout.ui.tmpl",         C .. "/gtklock/layout.ui",                "config/gtklock/layout.ui" },
  { "config/gtklock/style.css.tmpl",         C .. "/gtklock/style.css",                "config/gtklock/style.css" },
  { "config/gimp/gimp.css.tmpl",             S.USER_CONFIG .. "/gimp.css",             "config/gimp/gimp.css" },
  { "config/foot/foot.ini.tmpl",             C .. "/foot/signal-de/foot.ini",          "config/foot/foot.ini" },
  { "config/kitty/signal-de-theme.conf.tmpl",   C .. "/kitty/signal-de-theme.conf",          "config/kitty/signal-de-theme.conf" },
  { "config/alacritty/alacritty.toml.tmpl",  C .. "/alacritty/signal-de/alacritty.toml", "config/alacritty/alacritty.toml" },
  { "config/starship/starship.toml.tmpl",    C .. "/starship.toml",                   "config/starship.toml" },
  { "config/gtk/gtk-3.0/settings.ini.tmpl",  C .. "/gtk-3.0/settings.ini",             "config/gtk/gtk-3.0/settings.ini" },
  { "config/gtk/gtk-4.0/settings.ini.tmpl",  C .. "/gtk-4.0/settings.ini",             "config/gtk/gtk-4.0/settings.ini" },
}

local function template_enabled(src_rel)
  return Features.template_enabled(src_rel)
end

local function output_enabled(key)
  return Features.output_enabled(key)
end

local OUTPUT_PATHS = {
  ["config/niri/theme.kdl"] = C .. "/niri/theme.kdl",
  ["config/gtk/themes/Signal-Dark/gtk-3.0/gtk.css"] =
    S.THEMES_DIR .. "/Signal-Dark/gtk-3.0/gtk.css",
  ["config/gtk/themes/Signal-Light/gtk-3.0/gtk.css"] =
    S.THEMES_DIR .. "/Signal-Light/gtk-3.0/gtk.css",
  ["config/firefox/userChrome.css"] = S.USER_CONFIG .. "/firefox/userChrome.css",
  ["config/flectar/theme.conf"] = S.USER_CONFIG .. "/flectar-theme.conf",
  ["config/manuscript/theme.conf"] = S.USER_CONFIG .. "/manuscript-theme.conf",
  ["config/manuscript/gtksourceview-signal-dark.xml"] =
    S.USER_CONFIG .. "/gtksourceview/signal-dark.xml",
  ["config/manuscript/gtksourceview-signal-light.xml"] =
    S.USER_CONFIG .. "/gtksourceview/signal-light.xml",
}
for _, pair in ipairs(TEMPLATES) do OUTPUT_PATHS[pair[3]] = pair[2] end
-- Starship may redirect its config with STARSHIP_CONFIG; keep rendering and
-- Settings detection on the same active path.
OUTPUT_PATHS["config/starship.toml"] = ShellPrompt.config_path()

local function output_path(key, out_root)
  if out_root then return out_root .. "/" .. key end
  return assert(OUTPUT_PATHS[key], "unknown generated output: " .. tostring(key))
end

-- Build a theme table for a specific appearance (dark/light). In auto mode the
-- other mode's palette is derived from the same wallpaper; manual colors stay
-- the same for both.
local function variant_theme(t, appearance, cache)
  if cache and cache[appearance] then return cache[appearance] end
  local v = {}
  for k, val in pairs(t) do v[k] = val end
  v.appearance = appearance
  v.is_dark = appearance ~= "light"
  if t.theme_mode == "auto" and appearance ~= t.appearance then
    local Auto = require("signal.autotheme")
    local wp = require("signal.wallpaper").expand(t.wallpaper)
    local pal = Auto.palette(wp, appearance, t.palette_variant)
    if pal then
      for _, key in ipairs(M.COLOR_VARS) do v[key] = pal[key] end
    end
  end
  if cache then cache[appearance] = v end
  return v
end

local function gnome_accent_name(hex)
  local Auto = require("signal.autotheme")
  local r, g, b = Auto.hex_to_rgb(hex)
  local h, s = Auto.rgb_to_hsl(r, g, b)
  if s < 0.16 then return "slate" end
  local names = {
    blue = 220, teal = 185, green = 140, yellow = 50,
    orange = 25, red = 5, pink = 330, purple = 280,
  }
  local best, best_d = "blue", 999
  for name, hh in pairs(names) do
    local d = math.abs(h - hh) % 360
    if d > 180 then d = 360 - d end
    if d < best_d then best_d, best = d, name end
  end
  return best
end

local GSTATE_FILE = S.CACHE .. "/gsettings.state"
local gsettings_state_cache

local function load_gsettings_state()
  if gsettings_state_cache then return gsettings_state_cache end
  local state = {}
  for line in (U.read(GSTATE_FILE) or ""):gmatch("(.-)\n") do
    local key, value = line:match("^([%w%-]+)=(.*)$")
    if key then state[key] = value end
  end
  gsettings_state_cache = state
  return state
end

local function save_gsettings_state(state)
  local keys = {}
  for key in pairs(state) do keys[#keys + 1] = key end
  table.sort(keys)
  local lines = {}
  for _, key in ipairs(keys) do lines[#lines + 1] = key .. "=" .. tostring(state[key]) end
  U.mkdir(S.CACHE)
  U.write(GSTATE_FILE, table.concat(lines, "\n") .. "\n")
end

local function gsettings_get(schema_key)
  local ok, _, out = U.run("gsettings get " .. schema_key .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  out = U.trim(out or "")
  if #out >= 2 and ((out:sub(1, 1) == "'" and out:sub(-1) == "'") or
      (out:sub(1, 1) == '"' and out:sub(-1) == '"')) then
    out = out:sub(2, -2)
  end
  return out
end

local function gsettings_set(state, key, schema_key, value)
  -- Verify the live value, not just the cached state: dconf can drift (or be
  -- reset) independently, and skipping the write would leave Firefox/GTK on a
  -- stale light theme after a reload.
  local actual = gsettings_get(schema_key)
  if actual == value then
    if state[key] ~= value then state[key] = value; return true end
    return false
  end
  local ok = U.run("gsettings set " .. schema_key .. " " .. U.shell_quote(value) ..
    " 2>/dev/null", { log = "/dev/null" })
  if not ok then return false end
  state[key] = value
  return true
end

local function sync_gsettings(t)
  if not U.which("gsettings") then return end
  local state = load_gsettings_state()
  local changed = false
  local scheme = (t.appearance ~= "light") and "prefer-dark" or "default"
  local gtk_theme = (t.appearance ~= "light") and "Signal-Dark" or "Signal-Light"
  local icon_theme = icon_theme_for(t)
  local accent = gnome_accent_name(t.accent)
  local font = t.font .. " " .. t.font_size
  local mono = t.mono_font .. " " .. t.mono_size
  changed = gsettings_set(state, "color-scheme", "org.gnome.desktop.interface color-scheme", scheme) or changed
  changed = gsettings_set(state, "gtk-theme", "org.gnome.desktop.interface gtk-theme", gtk_theme) or changed
  if U.exists("/usr/share/icons/" .. icon_theme) or
     U.exists(S.HOME .. "/.local/share/icons/" .. icon_theme) then
    changed = gsettings_set(state, "icon-theme", "org.gnome.desktop.interface icon-theme", icon_theme) or changed
  end
  changed = gsettings_set(state, "accent-color", "org.gnome.desktop.interface accent-color", accent) or changed
  changed = gsettings_set(state, "font-name", "org.gnome.desktop.interface font-name", font) or changed
  changed = gsettings_set(state, "document-font-name", "org.gnome.desktop.interface document-font-name", font) or changed
  changed = gsettings_set(state, "monospace-font-name", "org.gnome.desktop.interface monospace-font-name", mono) or changed
  -- Niri scales outputs itself; GTK's extra text scaling would double-scale
  -- the configured point sizes (12 pt would render as 15 pt).
  changed = gsettings_set(state, "text-scaling-factor",
    "org.gnome.desktop.interface text-scaling-factor", "1.0") or changed
  -- Folder-first sorting for GTK3/portal file choosers and Nautilus (which
  -- reads the GTK file-chooser preference), plus native GTK4 dialogs.
  changed = gsettings_set(state, "filechooser-folders-first",
    "org.gtk.Settings.FileChooser sort-directories-first", "true") or changed
  changed = gsettings_set(state, "gtk4-filechooser-folders-first",
    "org.gtk.gtk4.Settings.FileChooser sort-directories-first", "true") or changed
  local wallpaper = require("signal.wallpaper").expand(t.wallpaper)
  if wallpaper and U.exists(wallpaper) then
    local uri = "file://" .. wallpaper
    changed = gsettings_set(state, "picture-uri", "org.gnome.desktop.background picture-uri", uri) or changed
    changed = gsettings_set(state, "picture-uri-dark", "org.gnome.desktop.background picture-uri-dark", uri) or changed
  end
  if changed then save_gsettings_state(state) end
end
local THEME_CACHE_VERSION = 3

local TEMPLATE_SOURCES = {
  "config/gtk/gtk-3.0/gtk.css.tmpl",
  "config/firefox/userChrome.css.tmpl",
  "config/flectar/theme.conf.tmpl",
  "config/manuscript/theme.conf.tmpl",
  "config/manuscript/gtksourceview.xml.tmpl",
  "lib/signal/login_bg.lua",
}
for _, pair in ipairs(TEMPLATES) do TEMPLATE_SOURCES[#TEMPLATE_SOURCES + 1] = pair[1] end

local CACHE_TARGETS = {
  "config/niri/theme.kdl",
  "config/gtk/themes/Signal-Dark/gtk-3.0/gtk.css",
  "config/gtk/themes/Signal-Light/gtk-3.0/gtk.css",
  "config/firefox/userChrome.css",
  "config/flectar/theme.conf",
  "config/manuscript/gtksourceview-signal-dark.xml",
  "config/manuscript/gtksourceview-signal-light.xml",
  "config/manuscript/theme.conf",
}
for _, pair in ipairs(TEMPLATES) do CACHE_TARGETS[#CACHE_TARGETS + 1] = pair[3] end

local function feed_hash(h, s)
  for i = 1, #s do
    h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
  end
  return h
end

-- Full rendered-output cache keyed by wallpaper SHA-1 + current config +
-- template contents. The config's wallpaper line is normalized out so a
-- palette prepared at add time matches the render on switch.
local function theme_cache_dir(t, conf_override)
  -- Refresh the live output cache before hashing so monitor/scale changes
  -- invalidate the greeter Niri output blocks (and other cached outputs).
  pcall(function() require("signal.display").outputs() end)
  local wallpaper = require("signal.wallpaper").expand(t.wallpaper)
  if not wallpaper or not U.exists(wallpaper) then return nil end
  local WP = require("signal.wallpapers")
  local sha = WP.sha1(wallpaper)
  if not sha then return nil end
  local base = WP.cache_dir_for_sha(sha)
  if not base then return nil end
  local conf = conf_override or U.read(M.conf_path()) or ""
  local lines = {}
  for line in (conf .. "\n"):gmatch("(.-)\n") do
    if not line:match("^%s*wallpaper%s*=") then
      lines[#lines + 1] = line
    end
  end
  local h = 2166136261
  h = feed_hash(h, table.concat(lines, "\n"))
  h = feed_hash(h, "theme-cache-v" .. tostring(THEME_CACHE_VERSION))
  h = feed_hash(h, sha)
  local login_src = require("signal.login_bg").effective(t)
  if login_src then
    local lst = WP.stat(login_src)
    h = feed_hash(h, "login-wallpaper:" .. tostring(login_src) .. ":" ..
      tostring(lst and lst.mtime or "") .. ":" .. tostring(lst and lst.size or ""))
  end
  local ident = login_identity()
  h = feed_hash(h, "identity:" .. ident.user .. ":" .. ident.full)
  local face = require("signal.avatar").effective()
  if face then
    local st = require("signal.wallpapers").stat(face)
    h = feed_hash(h, "avatar:" .. face .. ":" ..
      tostring(st and st.mtime or "") .. ":" .. tostring(st and st.size or ""))
  else
    h = feed_hash(h, "avatar:none")
  end
  local out_st = WP.stat(S.USER_CONFIG .. "/outputs.json")
  h = feed_hash(h, "outputs:" ..
    tostring(out_st and out_st.mtime or "") .. ":" ..
    tostring(out_st and out_st.size or ""))
  local Auto = require("signal.autotheme")
  h = feed_hash(h, "palette-v" .. tostring(Auto.CACHE_VERSION or 1))
  local IconDyn = require("signal.icon_theme_dynamic")
  h = feed_hash(h, "icon-dyn:" .. tostring(IconDyn.VERSION) .. ":" ..
    tostring(IconDyn.installed_name(t) or "static"))
  for _, rel in ipairs(TEMPLATE_SOURCES) do
    h = feed_hash(h, U.read(S.ROOT .. "/" .. rel) or ("missing:" .. rel))
  end
  -- Generator/mapping changes must invalidate cached output too.
  for _, rel in ipairs({
    "lib/signal/theme.lua", "lib/signal/autotheme.lua",
    "lib/signal/manuscript_theme.lua",
    "lib/signal/display.lua", "lib/signal/wallpapers.lua",
    "lib/signal/shell_prompt.lua", "lib/signal/avatar.lua",
    "lib/signal/login_bg.lua", "lib/signal/icon_theme_dynamic.lua",
    "lib/signal/icon_theme_build.lua", "lib/signal/features.lua",
  }) do
    h = feed_hash(h, U.read(S.ROOT .. "/" .. rel) or ("missing:" .. rel))
  end
  -- Installed Niri binary changes can alter the generated hotkey-overlay
  -- schema; use cheap metadata (avoid scanning the 130MB binary each render).
  local niri_bin = require("signal.deps").NIRI_BIN
  if U.exists(niri_bin) then
    local okm, _, stat = U.run("stat -c '%Y:%s' " .. U.shell_quote(niri_bin) .. " 2>/dev/null",
      { log = "/dev/null" })
    h = feed_hash(h, "niri:" .. (okm and stat or ""))
  end
  return base .. "/theme-cache-" .. string.format("%08x", h)
end

local function cache_hit(dir)
  if not dir or not U.exists(dir .. "/.ready") then return false end
  for _, rel in ipairs(CACHE_TARGETS) do
    if output_enabled(rel) and not U.read(dir .. "/" .. rel) then return false end
  end
  return true
end

local function write_outputs_from_cached(dir, t, force_prompt)
  for _, rel in ipairs(CACHE_TARGETS) do
    if output_enabled(rel) then
      local content = U.read(dir .. "/" .. rel)
      if not content then return false end
      local dst = output_path(rel)
      if rel ~= "config/starship.toml"
          or ShellPrompt.should_write_config(dst, t.prompt_style, force_prompt) then
        write_if_changed(dst, content)
      end
    end
  end
  return true
end

local function prune_theme_caches(dir, keep)
  local base = dir:match("^(.*)/theme%-cache%-[^/]+$")
  if not base then return end
  local p = io.popen("find " .. U.shell_quote(base) ..
    " -mindepth 1 -maxdepth 1 -type d -name 'theme-cache-*' -printf '%T@ %p\\n' 2>/dev/null | sort -nr")
  if not p then return end
  local stale = {}
  local idx = 0
  for line in p:lines() do
    idx = idx + 1
    if idx > (keep or 8) then
      local path = line:match("^%S+%s+(.*)$")
      if path and path ~= "" then stale[#stale + 1] = U.shell_quote(path) end
    end
  end
  p:close()
  if #stale > 0 then
    os.execute("rm -rf " .. table.concat(stale, " ") .. " >/dev/null 2>&1")
  end
end

function M.prune_theme_caches(keep)
  keep = keep or 8
  local root = S.CACHE .. "/wallpapers"
  if not U.exists(root) then return end
  local p = io.popen("find " .. U.shell_quote(root) ..
    " -mindepth 1 -maxdepth 1 -type d 2>/dev/null")
  if not p then return end
  local bases = {}
  for line in p:lines() do
    if line ~= "" then bases[#bases + 1] = line end
  end
  p:close()
  for _, base in ipairs(bases) do prune_theme_caches(base .. "/theme-cache-prune", keep) end
end

local function save_outputs_to_cache(dir, source_root, t)
  U.mkdir(dir)
  os.remove(dir .. "/.ready")
  for _, rel in ipairs(CACHE_TARGETS) do
    local src = source_root and (source_root .. "/" .. rel) or output_path(rel)
    local content = U.read(src)
    if rel == "config/starship.toml" and not source_root and t
        and not ShellPrompt.style_from_content(content) then
      -- Keep the cache ready with a renderable Signal prompt even when the
      -- live file is user-managed (the live custom file is left untouched).
      content = ShellPrompt.render_config(t, t.prompt_style) or content
    end
    if content then
      local dst = dir .. "/" .. rel
      U.mkdir(dst:match("^(.*)/[^/]+$"))
      U.write(dst, content)
    end
  end
  U.write(dir .. "/.ready", "ok\n")
  pcall(prune_theme_caches, dir, 8)
end

local LOCK_TEMPLATES = {
  ["config/greetd/regreet.toml"] = true,
  ["config/greetd/regreet.css"] = true,
  ["config/greetd/niri.kdl"] = true,
  ["config/greetd/gtkgreet.css"] = true,
  ["config/gtklock/layout.ui"] = true,
  ["config/gtklock/style.css"] = true,
}

local function render_outputs(t, out_root, force_prompt)
  local niri_out = output_path("config/niri/theme.kdl", out_root)
  U.mkdir(niri_out:match("^(.*)/[^/]+$"))
  M.render_niri(t, niri_out)
  local lock_t = require("signal.login_bg").palette(t)
  local m = M.mapping(t, lock_t)
  local lock_m = m
  if lock_t ~= t then lock_m = M.mapping(lock_t, lock_t) end
  for _, pair in ipairs(TEMPLATES) do
    if template_enabled(pair[1]) then
      local src = S.ROOT .. "/" .. pair[1]
      local dst = output_path(pair[3], out_root)
      if out_root or pair[3] ~= "config/starship.toml"
          or ShellPrompt.should_write_config(dst, t.prompt_style, force_prompt) then
        local tmpl = assert(U.read(src), "missing template " .. pair[1])
        local tmpl_m = LOCK_TEMPLATES[pair[3]] and lock_m or m
        write_if_changed(dst, U.render(tmpl, tmpl_m))
      end
    end
  end
  -- GTK3 themes: one per appearance so switching gtk-theme updates GTK3 apps
  -- live without restarting them.
  local gtk3_tmpl = assert(U.read(S.ROOT .. "/config/gtk/gtk-3.0/gtk.css.tmpl"),
    "missing template config/gtk/gtk-3.0/gtk.css.tmpl")
  local variant_cache = {}
  for _, pair in ipairs({ { "Signal-Dark", "dark" }, { "Signal-Light", "light" } }) do
    local variant = variant_theme(t, pair[2], variant_cache)
    local key = "config/gtk/themes/" .. pair[1] .. "/gtk-3.0/gtk.css"
    write_if_changed(output_path(key, out_root), U.render(gtk3_tmpl, M.mapping(variant)))
  end
  -- Firefox userChrome: embed both palettes so prefers-color-scheme switches
  -- dark/light live without rewriting the CSS or restarting Firefox.
  if output_enabled("config/firefox/userChrome.css") then
    local light_m = M.mapping(variant_theme(t, "light", variant_cache))
    local dark_m = M.mapping(variant_theme(t, "dark", variant_cache))
    local vars = {}
    for k, v in pairs(light_m) do vars[k] = tostring(v) end
    for k, v in pairs(dark_m) do vars["dark_" .. k] = tostring(v) end
    local src = S.ROOT .. "/config/firefox/userChrome.css.tmpl"
    local dst = output_path("config/firefox/userChrome.css", out_root)
    local tmpl = assert(U.read(src), "missing template config/firefox/userChrome.css.tmpl")
    write_if_changed(dst, U.render(tmpl, vars))
  end
  -- Flectar Mail: light/dark palettes plus Signal's layout scale. The patched
  -- app watches this file and applies it without touching its own settings.
  if output_enabled("config/flectar/theme.conf") then
    local light = variant_theme(t, "light", variant_cache)
    local dark = variant_theme(t, "dark", variant_cache)
    local vars = {
      mode = t.appearance == "light" and "light" or "dark",
      corner_radius = format_num(tonumber(t.corner_radius) or 5),
      spacing = format_num(tonumber(t.spacing) or 10),
      padding = format_num(tonumber(t.padding) or 10),
      light_primary = light.accent,
      light_bg = light.bg,
      light_surface = light.surface,
      light_fg = light.fg,
      light_border = light.border,
      dark_primary = dark.accent,
      dark_bg = dark.bg,
      dark_surface = dark.surface,
      dark_fg = dark.fg,
      dark_border = dark.border,
    }
    local src = S.ROOT .. "/config/flectar/theme.conf.tmpl"
    local dst = output_path("config/flectar/theme.conf", out_root)
    local tmpl = assert(U.read(src), "missing template config/flectar/theme.conf.tmpl")
    write_if_changed(dst, U.render(tmpl, vars))
  end
  -- Manuscript: light/dark markdown palette plus GtkSourceView schemes for
  -- edit/split modes. The patched app watches these files live.
  if output_enabled("config/manuscript/theme.conf") then
    local MT = require("signal.manuscript_theme")
    local light = variant_theme(t, "light", variant_cache)
    local dark = variant_theme(t, "dark", variant_cache)
    local mt_vars, light_roles, dark_roles = MT.vars(t, light, dark)
    local sv_src = S.ROOT .. "/config/manuscript/gtksourceview.xml.tmpl"
    local sv_tmpl = assert(U.read(sv_src),
      "missing template config/manuscript/gtksourceview.xml.tmpl")
    local function render_sv(roles, key, id, name)
      local vars = { id = id, name = name }
      for k, v in pairs(roles) do vars[k] = v end
      write_if_changed(output_path(key, out_root), U.render(sv_tmpl, vars))
    end
    -- Write the GtkSourceView schemes before the palette file the app watches,
    -- so a live refresh never rescans half-updated scheme XML.
    render_sv(light_roles, "config/manuscript/gtksourceview-signal-light.xml",
      "signal-light", "Signal Light")
    render_sv(dark_roles, "config/manuscript/gtksourceview-signal-dark.xml",
      "signal-dark", "Signal Dark")
    local src = S.ROOT .. "/config/manuscript/theme.conf.tmpl"
    local dst = output_path("config/manuscript/theme.conf", out_root)
    local tmpl = assert(U.read(src), "missing template config/manuscript/theme.conf.tmpl")
    write_if_changed(dst, U.render(tmpl, mt_vars))
  end
end

-- Render only the lock/login templates and background from the effective lock
-- wallpaper palette. Used when a lock wallpaper setting changes so desktop
-- outputs, GTK settings, and Firefox remain untouched.
function M.render_lock()
  local t = M.load()
  local LoginBg = require("signal.login_bg")
  local lock_t = LoginBg.palette(t)
  local m = M.mapping(t, lock_t)
  local lock_m = m
  if lock_t ~= t then lock_m = M.mapping(lock_t, lock_t) end
  for _, pair in ipairs(TEMPLATES) do
    if LOCK_TEMPLATES[pair[3]] and template_enabled(pair[1]) then
      local src = S.ROOT .. "/" .. pair[1]
      local dst = output_path(pair[3])
      local tmpl = assert(U.read(src), "missing template " .. pair[1])
      write_if_changed(dst, U.render(tmpl, lock_m))
    end
  end
  return t, lock_t
end

function M.render_display_outputs(raw)
  raw = raw or M.load_raw()
  local Display = require("signal.display")
  local content = Display.render_kdl(raw)
  local path = S.CONFIG_HOME .. "/niri/outputs.kdl"
  write_if_changed(path, content)
  write_if_changed(Display.SIGNATURE_FILE, Display.output_signature())
  -- World-readable per-profile display prefs for the login greeter, resolved
  -- at login time against the live monitor set (scale/primary/position).
  U.mkdir(S.GREETD_DIR)
  os.execute("chmod 775 " .. U.shell_quote(S.GREETD_DIR) .. " 2>/dev/null")
  write_if_changed(S.GREETD_DIR .. "/display.json", tostring(raw.display_outputs or "{}"))
  return content
end

-- Fast path for Date & Time preferences: only the Waybar clock and ReGreet
-- template depend on time/date format, while the lock screen and calendar
-- read theme.conf live. Avoids regenerating every palette-derived output.
function M.render_clock_settings(t)
  t = t or M.load()
  -- Build only the handful of placeholders these two templates use, avoiding
  -- the full mapping (login-background composition, icon math, etc.).
  local regreet_cur = U.read(OUTPUT_PATHS["config/greetd/regreet.toml"]) or ""
  local greeter_wallpaper = regreet_cur:match('\npath = "([^"]*)"')
  local lock_t = require("signal.login_bg").palette(t)
  local spacing_num = tonumber(t.spacing) or 10
  local Display = require("signal.display")
  local enabled_outputs = Display.enabled_outputs(t)
  local waybar_output = ""
  if #enabled_outputs > 1 then
    local primary = Display.primary_output(t) or enabled_outputs[1]
    if primary and primary.name and primary.name ~= "" then
      waybar_output = '  "output": ["' .. primary.name:gsub('"', '\\"') .. '"],'
    end
  end
  local m = {
    clock_time_pattern = DT.time_pattern(t),
    clock_date_short = DT.date_short(t),
    clock_date_long = DT.date_long(t),
    spacing_double = format_num(spacing_num * 2),
    waybar_output = waybar_output,
    waybar_icon_rise = tostring(-math.floor(
      (tonumber(t.font_size) or 12) * 96 / 72 * 0.225 * 1024 + 0.5)),
    waybar_icon_ref = string.format(
      '<span font_family=\\"%s\\" foreground=\\"#00000000\\">\u{200b}</span>', t.font),
    font = t.font,
    greeter_font_size = format_num((tonumber(t.font_size) or 12) * 1.25),
    greeter_prefer_dark = (lock_t.appearance ~= "light") and "true" or "false",
    icon_theme = icon_theme_for(t),
    login_icon_theme = require("signal.avatar").theme_name(),
    login_icon_data_dir = require("signal.avatar").theme_data_dir(),
    login_fit = require("signal.login_bg").login_fit(t),
    greeter_wallpaper = greeter_wallpaper,
  }
  if not greeter_wallpaper then
    local full = M.mapping(t, lock_t)
    m.greeter_wallpaper = full.greeter_wallpaper
  end
  local changed = {}
  local wanted = {
    ["config/waybar/config.jsonc"] = true,
    ["config/greetd/regreet.toml"] = true,
  }
  for _, pair in ipairs(TEMPLATES) do
    if wanted[pair[3]] and template_enabled(pair[1]) then
      local tmpl = assert(U.read(S.ROOT .. "/" .. pair[1]),
        "missing template " .. pair[1])
      if write_if_changed(pair[2], U.render(tmpl, m)) then
        changed[pair[3]] = true
      end
    end
  end
  return t, changed
end

local function niri_config_valid(log)
  local bin = require("signal.deps").NIRI_BIN
  if not U.exists(bin) then return true end
  local ok, _, out = U.run(bin .. " validate", { log = "/dev/null" })
  if not ok then
    if log then log("niri validate failed: " .. U.truncate(out or "", 400)) end
    return false
  end
  return true
end

-- The login greeter's staging files must be world-readable so _greetd can read
-- them regardless of the user's umask. The home ACL grants only traverse (`x`);
-- the read access comes from these explicit world-readable permissions.
local function chmod_greeter_staging()
  local dir = S.GREETD_DIR
  local parent = S.HOME .. "/.signal-de-login-bg"
  if U.exists(parent) then
    os.execute("chmod 755 " .. U.shell_quote(parent) .. " 2>/dev/null")
  end
  if not U.exists(dir) then return end
  os.execute("chmod 755 " .. U.shell_quote(dir) .. " 2>/dev/null")
  os.execute("chmod 644 " .. U.shell_quote(dir) .. "/* 2>/dev/null")
end

function M.render(opts)
  opts = opts or {}
  local t = M.load()
  pcall(function()
    require("signal.icon_theme_dynamic").ensure_active(t)
  end)
  local force_prompt = ShellPrompt.take_force_render()
  local cache_dir = theme_cache_dir(t)
  local from_cache = cache_hit(cache_dir) and
    write_outputs_from_cached(cache_dir, t, force_prompt)
  if not from_cache then
    M.render_display_outputs(t)
    render_outputs(t, nil, force_prompt)
    if cache_dir then
      pcall(save_outputs_to_cache, cache_dir, nil, t)
    end
  else
    M.render_display_outputs(t)
  end
  chmod_greeter_staging()
  ConfigLayout.ensure(function() end, false)
  -- Validate the composed Niri config before reporting success. An unknown
  -- rule keyword makes Niri reject the whole config and fall back to defaults,
  -- which silently drops every Signal theme rule; catch that here instead of
  -- reporting a clean render.
  if not niri_config_valid(opts.log) then
    -- Drop the cache entry so the next render retries the real files.
    if cache_dir then pcall(U.rm, cache_dir) end
    error("generated Niri config failed validation", 0)
  end
  sync_gsettings(t)
  return t
end

-- Pre-render a wallpaper's theme files into its SHA-1 cache directory without
-- touching the live config or running gsettings. Optional opts.appearance /
-- opts.palette_variant / opts.theme_mode precompute non-active settings too.
function M.warm_wallpaper_cache(wallpaper_path, log, opts)
  opts = opts or {}
  local raw = M.load_raw()
  raw.wallpaper = wallpaper_path
  if opts.appearance then raw.appearance = opts.appearance end
  if opts.palette_variant then raw.palette_variant = opts.palette_variant end
  if opts.theme_mode then raw.theme_mode = opts.theme_mode end
  local Auto = require("signal.autotheme")
  local pal, err = Auto.palette(wallpaper_path, raw.appearance, raw.palette_variant)
  if not pal then
    if log then log("theme warm: " .. tostring(err)) end
    return false
  end
  local t = {}
  for k, v in pairs(raw) do t[k] = v end
  if raw.theme_mode == "auto" then
    for _, key in ipairs(M.COLOR_VARS) do
      if pal[key] then t[key] = pal[key] end
    end
    t.name = "auto"
  end
  if raw.appearance == "auto" then
    t.appearance = pal.appearance or "dark"
  end
  t.is_dark = t.appearance ~= "light"
  local conf_override = nil
  if opts.appearance or opts.palette_variant or opts.theme_mode then
    local lines = {}
    local seen = {}
    local overrides = {
      appearance = opts.appearance,
      palette_variant = opts.palette_variant,
      theme_mode = opts.theme_mode,
    }
    local function add_line(line, key)
      if key and overrides[key] ~= nil then
        line = key .. "=" .. tostring(overrides[key])
      end
      lines[#lines + 1] = line
      if key then seen[key] = true end
    end
    for line in (U.read(M.conf_path()) or ""):gmatch("(.-)\n") do
      local key = line:match("^([%w_]+)=")
      add_line(line, key)
    end
    for key, value in pairs(overrides) do
      if value ~= nil and not seen[key] then
        lines[#lines + 1] = key .. "=" .. tostring(value)
      end
    end
    conf_override = table.concat(lines, "\n") .. "\n"
  end
  local cache_dir = theme_cache_dir(t, conf_override)
  if not cache_dir then return false end
  if cache_hit(cache_dir) then return true end
  local tmp = S.CACHE .. "/theme-warm-" .. tostring(os.time()) .. "-" ..
    tostring(math.random(100000, 999999))
  U.rm(tmp)
  U.mkdir(tmp)
  local ok, rerr = pcall(render_outputs, t, tmp)
  if ok then
    pcall(save_outputs_to_cache, cache_dir, tmp)
  else
    if log then log("theme warm failed: " .. tostring(rerr)) end
  end
  U.rm(tmp)
  return ok
end

-- Batch-update keys in ~/.config/signal-de/theme.conf, preserving comments and ordering.
function M.set_many(values)
  if raw_override then
    for k, v in pairs(values) do raw_override[k] = tostring(v) end
    return true
  end
  local path = M.conf_path()
  local text = assert(U.read(path))
  local lines, seen = {}, {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local key = line:match("^([%w_]+)=")
    if key and values[key] ~= nil then
      lines[#lines + 1] = key .. "=" .. tostring(values[key])
      seen[key] = true
    elseif line ~= "" or #lines > 0 then
      lines[#lines + 1] = line
    end
  end
  if lines[#lines] == "" then lines[#lines] = nil end
  -- Stable order for appended keys.
  local extra = {}
  for key in pairs(values) do
    if not seen[key] then extra[#extra + 1] = key end
  end
  table.sort(extra)
  for _, key in ipairs(extra) do
    lines[#lines + 1] = key .. "=" .. tostring(values[key])
  end
  assert(U.write(path, table.concat(lines, "\n") .. "\n"))
end

function M.set(key, value)
  M.set_many({ [key] = value })
end

function M.accent_foreground(accent_hex, appearance)
  return require("signal.autotheme").accent_foreground(accent_hex, appearance)
end

local accent_foreground = M.accent_foreground

function M.apply(spec, defer_render)
  spec = spec or ""
  if spec == "auto" then
    M.set_many({ theme_mode = "auto", name = "auto" })
    return defer_render and M.load() or M.render()
  end
  if spec == "manual" then
    local t = M.load()
    local values = { theme_mode = "manual", name = "custom" }
    for _, key in ipairs(M.COLOR_VARS) do values[key] = t[key] end
    M.set_many(values)
    return defer_render and M.load() or M.render()
  end
  if spec == "" then return M.load() end

  local effective_appearance = M.load().appearance
  local accent
  if M.PRESETS[spec] then
    accent = M.PRESETS[spec]
    M.set_many({ theme_mode = "manual", name = spec, accent = accent,
                 accent_fg = accent_foreground(accent, effective_appearance) })
  elseif spec:match("^#%x%x%x%x%x%x$") then
    accent = spec
    M.set_many({ theme_mode = "manual", name = "custom", accent = accent,
                 accent_fg = accent_foreground(accent, effective_appearance) })
  else
    error("unknown theme preset or color: " .. spec)
  end
  return defer_render and M.load() or M.render()
end

return M
