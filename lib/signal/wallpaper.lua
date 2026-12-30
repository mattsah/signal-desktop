-- Background wallpaper management (swaybg now; animated tools can plug in here later).
local S = require("signal")
local U = require("signal.util")

local M = {}

local output_size_cache

local function swaybg_bin()
  local in_path = U.which("swaybg")
  if in_path then return in_path end
  local local_bin = S.LOCAL_BIN .. "/swaybg"
  if U.exists(local_bin) then return local_bin end
  return nil
end

function M.expand(path)
  if not path or path == "" then return nil end
  if path:sub(1, 2) == "~/" then
    return (os.getenv("HOME") or "") .. path:sub(2)
  end
  return path
end

function M.config()
  local t = require("signal.theme").load()
  return {
    path = M.expand(t.wallpaper),
    mode = t.wallpaper_mode or "fill",
    color = (t.bg or "#000000"):gsub("^#", ""),
  }
end

function M.output_size()
  if output_size_cache then return output_size_cache[1], output_size_cache[2] end
  local w, h
  local ok, _, out = U.run("niri-sde msg --json focused-output 2>/dev/null", { log = "/dev/null" })
  if ok and out and out ~= "" then
    local Json = require("signal.json")
    local data = Json.decode(out)
    if type(data) == "table" then
      local idx = tonumber(data.current_mode)
      local mode = data.modes and (idx and data.modes[idx + 1] or data.modes[1])
      if mode and mode.width and mode.height then
        w, h = tonumber(mode.width), tonumber(mode.height)
      elseif type(data.logical) == "table" then
        local scale = tonumber(data.logical.scale) or 1
        w = (tonumber(data.logical.width) or 1920) * scale
        h = (tonumber(data.logical.height) or 1080) * scale
      end
    end
  end
  if not w or not h then
    local ok2, Display = pcall(require, "signal.display")
    if ok2 and Display then
      for _, out in ipairs(Display.outputs()) do
        local pw, ph = Display.physical_size(out)
        if pw then w, h = pw, ph; break end
      end
    end
  end
  w = math.floor((w or 1920) + 0.5)
  h = math.floor((h or 1080) + 0.5)
  output_size_cache = { w, h }
  return w, h
end

function M.stop(opts)
  opts = opts or {}
  if U.which("pkill") then
    U.run("pkill -x swaybg", { log = "/dev/null" })
    if not opts.fast and U.which("pgrep") then
      for _ = 1, 12 do
        if not U.run("pgrep -x swaybg >/dev/null 2>&1", { log = "/dev/null" }) then break end
        os.execute("sleep 0.01")
      end
    end
  end
end

local function spawn_bg(bin, image, mode, color, logfile)
  local cmd = "setsid " .. U.shell_quote(bin) .. " -i " .. U.shell_quote(image) ..
              " -m " .. U.shell_quote(mode) ..
              " -c " .. U.shell_quote(color) ..
              " > " .. U.shell_quote(logfile) .. " 2>&1 < /dev/null &"
  os.execute(cmd)
end

-- Lightweight background preview: uses the precomposed display cache only, so
-- card navigation never blocks on ImageMagick or a full theme render.
function M.preview(path, raw)
  local WP = require("signal.wallpapers")
  local expanded = M.expand(path)
  if not expanded or not U.exists(expanded) then return false end
  raw = raw or require("signal.theme").load_raw()
  local t = require("signal.theme").load()
  local color = tostring(t.bg or raw.bg or "#000000"):gsub("#", "")
  local mode = raw.wallpaper_mode or "fill"
  local image = WP.display_cache_path(expanded, { mode = mode, bg = t.bg or raw.bg })
  local use_mode = mode
  if image and U.exists(image) then
    use_mode = "fill"
  else
    image = expanded
    WP.spawn_prepare_path(expanded)
  end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("NIRI_SOCKET")) then return false end
  local bin = swaybg_bin()
  if not bin then return false end
  M.stop({ fast = true })
  U.mkdir(S.LOGS)
  spawn_bg(bin, image, use_mode, color, S.LOGS .. "/swaybg.log")
  return true
end

function M.start(log, opts)
  opts = opts or {}
  log = log or function() end
  local cfg = M.config()
  if not cfg.path or cfg.path == "" then
    log("no wallpaper configured")
    return true
  end
  if not U.exists(cfg.path) then
    return false, "wallpaper image not found: " .. cfg.path
  end
  if opts.dry_run then
    log("would set wallpaper to " .. cfg.path .. " (" .. cfg.mode .. ")")
    return true
  end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("NIRI_SOCKET")) then
    log("no Wayland session; wallpaper skipped")
    return true
  end

  local bin = swaybg_bin()
  if not bin then
    return false, "swaybg is not installed (run ./signal install); keeping background color"
  end

  local WP = require("signal.wallpapers")
  local display = WP.display_cache_path(cfg.path, {
    mode = cfg.mode,
    bg = "#" .. cfg.color,
  })
  if not (display and U.exists(display)) then
    display = nil
    WP.spawn_prepare_path(cfg.path)
  end
  local image = display or cfg.path
  local mode = display and "fill" or cfg.mode

  M.stop()
  U.mkdir(S.LOGS)
  local logfile = S.LOGS .. "/swaybg.log"
  -- swaybg runs on the background layer-shell; setsid detaches it from our shell.
  spawn_bg(bin, image, mode, cfg.color, logfile)
  pcall(require("signal.backdrop").refresh, log)
  log("wallpaper set to " .. cfg.path .. " (" .. cfg.mode .. ")")
  return true
end

return M
