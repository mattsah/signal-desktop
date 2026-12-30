-- Muted, slightly blurred wallpaper copy used as the Niri overview backdrop.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.PIDFILE = S.CACHE .. "/backdrop.pid"
M.STATEFILE = S.CACHE .. "/backdrop.state"

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function pid_alive(pid)
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find("signal-de-backdrop", 1, true) ~= nil
end

local function screen_size()
  local ok, Display = pcall(require, "signal.display")
  if ok and Display then
    local w, h = Display.screen_logical_size()
    if w and h then return w, h end
  end
  return 1920, 1080
end

local function mtime(path)
  local ok, _, out = U.run("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  return tonumber((out or ""):match("%d+"))
end

-- Generate the backdrop image cache if needed; returns path, signature.
function M.prepare(raw, log)
  raw = raw or require("signal.theme").load_raw()
  local src = require("signal.wallpaper").expand(raw.wallpaper)
  if not src or not U.exists(src) then return nil, nil, "no wallpaper configured" end
  local tool = U.which("magick") or U.which("convert")
  if not tool then return nil, nil, "ImageMagick is not installed" end

  local mode = raw.wallpaper_mode or "fill"
  local bg = tostring(raw.bg or "#121315")
  if not bg:match("^#%x%x%x%x%x%x$") then bg = "#121315" end
  local sw, sh = screen_size()
  local aspect = sw / sh
  local base_h = 270
  local base_w = math.max(1, math.floor(base_h * aspect + 0.5))
  local out_w = 1280
  local out_h = math.max(1, math.floor(out_w / aspect + 0.5))

  local WP = require("signal.wallpapers")
  local sha = WP.sha1(src) or "unknown"
  local dir = WP.cache_dir_for_sha(sha) or (S.CACHE .. "/wallpapers/unknown")
  U.mkdir(dir)
  local dest = dir .. "/backdrop-" .. mode .. "-" .. bg:sub(2) .. "-" ..
    out_w .. "x" .. out_h .. ".jpg"
  local signature = table.concat({ src, sha, mode, bg,
    tostring(sw), tostring(sh), out_w .. "x" .. out_h }, "|")

  if U.exists(dest) then
    return dest, signature
  end

  local pre = ""
  if (mode == "center" or mode == "tile") and sw > 0 and base_w < sw then
    pre = string.format("-resize '%.4f%%' ", (base_w / sw) * 100)
  end
  local ops
  if mode == "fit" then
    ops = "-resize '" .. base_w .. "x" .. base_h .. "' -gravity center -extent " ..
      base_w .. "x" .. base_h
  elseif mode == "stretch" then
    ops = "-resize '" .. base_w .. "x" .. base_h .. "!'"
  elseif mode == "center" then
    ops = pre .. "-gravity center -extent " .. base_w .. "x" .. base_h
  elseif mode == "tile" then
    ops = pre .. "-write mpr:backdrop +delete -size " .. base_w .. "x" .. base_h ..
      " tile:mpr:backdrop"
  else
    ops = "-thumbnail '" .. base_w .. "x" .. base_h .. "^' -gravity center -extent " ..
      base_w .. "x" .. base_h
  end

  local cmd = tool .. " " .. U.shell_quote(src) ..
    " -auto-orient -background " .. U.shell_quote(bg) .. " " .. ops ..
    " -modulate 82,38,100 -blur 0x5 -resize '" .. out_w .. "x" .. out_h .. "!'" ..
    " -alpha remove -alpha off -quality 86 " .. U.shell_quote(dest) .. " 2>/dev/null"
  local ok = U.run(cmd, { log = "/dev/null" })
  if ok and U.exists(dest) then
    if log then log("overview backdrop derived from " .. src) end
    return dest, signature
  end
  return nil, nil, "could not generate overview backdrop"
end

function M.is_current(signature, dest)
  if not signature or not dest or not U.exists(dest) then return false end
  local pid = tonumber((U.read(M.PIDFILE) or ""):match("^%s*(%d+)"))
  if not pid or not pid_alive(pid) then return false end
  local state = (U.read(M.STATEFILE) or ""):match("^%s*(.-)%s*$")
  return state == signature
end

function M.stop_old()
  local pid = tonumber((U.read(M.PIDFILE) or ""):match("^%s*(%d+)"))
  if not pid or pid == own_pid() or not pid_alive(pid) then return end
  os.execute("kill -TERM " .. tostring(pid) .. " >/dev/null 2>&1")
  for _ = 1, 20 do
    if not pid_alive(pid) then break end
    os.execute("sleep 0.02")
  end
  if pid_alive(pid) then os.execute("kill -KILL " .. tostring(pid) .. " >/dev/null 2>&1") end
end

function M.register(signature)
  U.write(M.PIDFILE, tostring(own_pid()) .. "\n")
  U.write(M.STATEFILE, tostring(signature or "") .. "\n")
end

function M.unregister()
  local pid = tonumber((U.read(M.PIDFILE) or ""):match("^%s*(%d+)"))
  if pid and pid == own_pid() then os.remove(M.PIDFILE) end
end

-- Called after swaybg starts; refresh runs asynchronously in its own helper
-- process so it never slows wallpaper changes or previews.
function M.refresh(log)
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("NIRI_SOCKET")) then return end
  local helper = U.which("signal-de-backdrop") or (S.ROOT .. "/bin/signal-de-backdrop")
  if not helper or not U.exists(helper) then return end
  U.mkdir(S.LOGS)
  local logfile = S.LOGS .. "/backdrop.log"
  os.execute("setsid " .. U.shell_quote(helper) .. " >> " .. U.shell_quote(logfile) ..
    " 2>&1 < /dev/null &")
  if log then log("overview backdrop refreshing") end
end

return M
