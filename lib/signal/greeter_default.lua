-- Render the greeter's default (fallback) bundle from the committed fixed config
-- (theme/greetd-default.conf) and the committed default wallpaper. Fully
-- deterministic: fixed palette, no runtime wallpaper, no ImageMagick, no user
-- config. Geometry (disc/clock/date/fonts) is a fixed fallback here — the
-- patched ReGreet and gtklock override it dynamically from the output at
-- runtime, so the committed values only serve unpatched fallbacks.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.CONF = S.ROOT .. "/theme/greetd-default.conf"
M.WALLPAPER = S.ROOT .. "/assets/greetd-default/wallpaper.jpg"
M.OUT_DIR = "/usr/share/signal-de/greetd-default"

local function read_conf(path)
  local t = {}
  local text = U.read(path)
  if not text then return t end
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if k then t[k] = v end
  end
  return t
end

local function fmt(n)
  n = tonumber(n) or 0
  if math.abs(n - math.floor(n + 0.5)) < 0.001 then
    return tostring(math.floor(n + 0.5))
  end
  return string.format("%.2f", n)
end

-- The fixed template mapping: palette + identity from the committed config,
-- with a fixed 600px-disc geometry fallback (overridden at runtime).
function M.mapping()
  local c = read_conf(M.CONF)
  local DT = require("signal.datetime")
  local t = {
    time_format = c.time_format or "12h",
    date_format = c.date_format or "month_day",
    week_start = c.week_start or "sunday",
  }
  return {
    bg = c.bg or "#121214",
    surface = c.surface or "#1e1e22",
    surface_alt = c.surface_alt or "#2c2b31",
    fg = c.fg or "#e5e5e6",
    muted = c.muted or "#a6a5ac",
    border = c.border or "#494851",
    accent = c.accent or "#cf7794",
    accent_fg = c.accent_fg or "#141415",
    urgent = c.urgent or "#d66f90",
    font = c.font or "Source Sans Pro",
    corner_radius = c.corner_radius or "5",
    button_padding_half = fmt((tonumber(c.padding) or 10) * 0.75),
    login_disc_px = "600",
    login_disc_radius_px = "300",
    login_clock_px = "72",
    login_date_px = "20",
    greeter_wallpaper = M.OUT_DIR .. "/wallpaper.jpg",
    greeter_prefer_dark = "true",
    login_fit = "cover",
    greeter_font_size = fmt((tonumber(c.font_size) or 12) * 1.25),
    login_icon_theme = "Signal-Candy-Dark",
    -- No per-user display prefs in the default bundle: the compositor
    -- auto-arranges until the resolver re-renders for the selected user.
    greeter_outputs_kdl = "",
    login_icon_data_dir = "/usr/local/share:/usr/share",
    clock_time_pattern = DT.time_pattern(t),
    clock_date_long = DT.date_long(t),
  }
end

-- Render the greeter templates + copy the wallpaper into out_dir. Pure/deterministic.
function M.render(out_dir, log)
  out_dir = out_dir or M.OUT_DIR
  log = log or function() end
  local m = M.mapping()
  U.mkdir(out_dir)
  for _, pair in ipairs({
    { S.ROOT .. "/config/greetd/regreet.toml.tmpl", out_dir .. "/regreet.toml" },
    { S.ROOT .. "/config/greetd/regreet.css.tmpl", out_dir .. "/regreet.css" },
    { S.ROOT .. "/config/greetd/niri.kdl.tmpl", out_dir .. "/niri.kdl" },
  }) do
    local tmpl = assert(U.read(pair[1]), "missing template " .. pair[1])
    assert(U.write(pair[2], U.render(tmpl, m)))
  end
  if U.exists(M.WALLPAPER) then
    U.run("cp -f -- " .. U.shell_quote(M.WALLPAPER) .. " " ..
      U.shell_quote(out_dir .. "/wallpaper.jpg"), { log = "/dev/null" })
  end
  log("rendered greeter default bundle to " .. out_dir)
  return true
end

-- Render + install the world-readable fallback bundle at install/update time.
function M.install(log, opts)
  opts = opts or {}
  log = log or function() end
  if opts.dry_run then
    log("would render the greeter default bundle to " .. M.OUT_DIR)
    return true
  end
  local staging = S.CACHE .. "/greetd-default"
  U.rm(staging)
  local ok = M.render(staging, log)
  if not ok then return false, "greeter default render failed" end
  local Sudo = require("signal.sudo")
  local ok2 = U.run(Sudo.prefix() .. "install -d -m 0755 " .. U.shell_quote(M.OUT_DIR) ..
    " && " .. Sudo.prefix() .. "install -m 0644 " ..
    U.shell_quote(staging .. "/regreet.toml") .. " " ..
    U.shell_quote(staging .. "/regreet.css") .. " " ..
    U.shell_quote(staging .. "/niri.kdl") .. " " ..
    U.shell_quote(staging .. "/wallpaper.jpg") .. " " ..
    U.shell_quote(M.OUT_DIR), { log = "/dev/null" })
  if not ok2 then return false, "could not install the greeter default bundle" end
  log("installed greeter default bundle to " .. M.OUT_DIR)
  return true
end

return M
