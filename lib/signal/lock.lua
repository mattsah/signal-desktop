-- Lock-screen helper: prepares the shared login background and launches the
-- Signal-styled gtklock (ext-session-lock) lock screen.
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local DT = require("signal.datetime")
local Fade = require("signal.fade")

local M = {}

-- Wait for a path to contain a non-empty file. Preparation writes atomically
-- with a temporary sibling, so this also avoids handing gtklock half an image.
local function wait_for_file(path, timeout_s)
  local steps = math.max(1, math.floor((timeout_s or 1) / 0.025))
  for _ = 1, steps do
    if U.exists(path) and (U.file_size(path) or 0) > 0 then return true end
    os.execute("sleep 0.025")
  end
  return U.exists(path) and (U.file_size(path) or 0) > 0
end

-- Lock screen shares the login wallpaper (scaled, world-readable copy) so login
-- and lock stay pixel-identical; the frosted disc is drawn by the CSS theme.
-- Never launch the lock client unless the wallpaper is ready; dry-run relaxes
-- this to keep the command printable in isolated environments.
function M.prepare(raw, log, opts)
  raw = raw or T.load_raw()
  opts = opts or {}
  local LoginBg = require("signal.login_bg")
  local image = LoginBg.prepare(raw, log)
  if image and U.exists(image) and (U.file_size(image) or 0) > 0 then
    return image
  end
  if opts.allow_fallback then
    local src = LoginBg.effective(raw)
    return src
  end
  if log then log("lock background unavailable before launch") end
  return nil
end

-- Prefer the source-built, geometry-patched locker (gtklock-sde); fall back to
-- the system gtklock package, then the user-local extracted Debian package under
-- ~/.cache/signal-de/gtklock (which needs its bundled libgtk-session-lock).
function M.resolve_bin()
  local envbin = os.getenv("SIGNAL_GTKLOCK_BIN")
  if envbin and envbin ~= "" and U.exists(envbin) then
    return envbin, nil
  end
  local built = require("signal.deps").GTKLOCK_BIN
  if U.exists(built) then return built, nil end
  local sysbin = U.which("gtklock")
  if sysbin then return sysbin, nil end
  local root = S.CACHE .. "/gtklock"
  local bin = root .. "/usr/bin/gtklock"
  local libdir = root .. "/usr/lib/x86_64-linux-gnu"
  if U.exists(bin) and U.exists(libdir .. "/libgtk-session-lock.so.0") then
    return bin, libdir
  end
  return nil
end

function M.command(log, bin, libdir, opts)
  opts = opts or {}
  local raw = T.load_raw()
  local Avatar = require("signal.avatar")
  Avatar.prepare(T.load(), log)
  local image = M.prepare(raw, log, opts)
  if not image and not opts.dry_run then return nil end
  if image then wait_for_file(image, 1) end
  if not image and opts.dry_run then image = false end
  local style = S.CONFIG_HOME .. "/gtklock/style.css"
  local layout = S.CONFIG_HOME .. "/gtklock/layout.ui"

  local args = { bin or "gtklock" }
  local function add(flag, value)
    args[#args + 1] = flag
    args[#args + 1] = value
  end
  add("--layout", layout)
  add("--style", style)
  add("--time-format", DT.time_pattern(raw))
  add("--date-format", DT.date_long(raw))
  if image and image ~= false and U.exists(image) then
    add("--background", image)
    add("--background-fit", require("signal.login_bg").login_fit(raw))
  end

  local envs = {}
  if libdir then envs[#envs + 1] = "LD_LIBRARY_PATH=" .. libdir end
  envs[#envs + 1] = "XDG_CONFIG_HOME=" .. Avatar.lock_config_dir()
  envs[#envs + 1] = "GSETTINGS_BACKEND=keyfile"
  envs[#envs + 1] = "XDG_DATA_DIRS=" .. Avatar.theme_data_dir() ..
    ":/usr/local/share:/usr/share"
  -- gtklock (GTK3) renders at the integer scale (ceil of the fractional scale),
  -- so pass the real fractional scale so its dynamic geometry stays
  -- pixel-identical to the GTK4 greeter.
  do
    local Display = require("signal.display")
    local primary = Display.primary_output(raw)
    local scale = primary and primary.logical and primary.logical.scale
    if scale then envs[#envs + 1] = "SIGNAL_GTKLOCK_SCALE=" .. tostring(scale) end
  end
  local parts = { "env" }
  for _, e in ipairs(envs) do parts[#parts + 1] = U.shell_quote(e) end
  for _, a in ipairs(args) do parts[#parts + 1] = U.shell_quote(a) end
  return table.concat(parts, " ")
end

-- Query logind's LockedHint for this session. Returns true/false, or nil when
-- logind/loginctl is unavailable (e.g. nested or test environments).
function M.locked_hint()
  local id = os.getenv("XDG_SESSION_ID")
  if not id or id == "" then return nil end
  local ok, _, out = U.run("loginctl show-session " .. U.shell_quote(id) ..
    " -p LockedHint --value 2>/dev/null", { log = "/dev/null" })
  if not ok then return nil end
  local val = U.trim(out or "")
  if val == "yes" then return true end
  if val == "no" then return false end
  return nil
end

local function gtklock_running()
  return U.run("pgrep -x gtklock >/dev/null 2>&1", { log = "/dev/null" })
end

function M.wait_locked(timeout_s)
  local steps = math.max(1, math.floor((timeout_s or 5) / 0.05))
  local saw_hint = false
  for i = 1, steps do
    local hint = M.locked_hint()
    if hint == true then return true end
    if hint ~= nil then saw_hint = true end
    if hint == nil and i >= 7 and gtklock_running() then return true end
    os.execute("sleep 0.05")
  end
  if not saw_hint and gtklock_running() then return true end
  return false
end

function M.run(log, opts)
  if type(opts) == "boolean" then opts = { dry_run = opts } end
  opts = opts or {}
  local dry_run = opts.dry_run == true
  local no_fade = opts.no_fade == true
  local wait = opts.wait ~= false
  local bin, libdir = M.resolve_bin()
  if dry_run then
    local fade_ms = opts.idle and Fade.duration_ms() or Fade.standard_ms()
    if not no_fade and fade_ms > 0 then
      if opts.idle then
        print("niri-sde msg action signal-idle-lock-fade --duration-ms " ..
          tostring(fade_ms) .. " --cancel-path <temporary>")
      else
        print("niri-sde msg action signal-lock-fade --duration-ms " .. tostring(fade_ms))
      end
    end
    print(M.command(log, bin, libdir, { dry_run = true, allow_fallback = true }))
    return true, { dry_run = true }
  end
  if not bin then
    if log then log("gtklock is not installed") end
    return false
  end

  local info = {
    already_locked = false, fade_active = false, fade_ms = 0,
    canceled = false, reveal_ms = 0,
  }
  if M.locked_hint() == true then
    if no_fade then Fade.clear(log) end
    if log then log("session already locked") end
    info.already_locked = true
    return true, info
  end
  if gtklock_running() then
    if log then log("lock screen already starting") end
    if wait and not M.wait_locked(opts.timeout) then return false, info end
    if no_fade then Fade.clear(log) end
    return true, info
  end

  local function launch_gtklock(cmd)
    if not cmd then
      if log then log("could not prepare lock screen assets") end
      return false
    end
    U.mkdir(S.LOGS)
    local logfile = S.LOGS .. "/gtklock.log"
    local launch = "setsid " .. cmd .. " >> " .. U.shell_quote(logfile) ..
      " 2>&1 < /dev/null &"
    local ok_launch = os.execute(launch)
    if not (ok_launch == true or ok_launch == 0) then
      if log then log("could not start gtklock") end
      return false
    end
    return true
  end

  -- Prepare the login wallpaper and avatar before starting the fade or the lock
  -- client. A failed generation used to leave gtklock staring at a
  -- missing/stale background while the lock session was already being created.
  local lock_cmd = M.command(log, bin, libdir)
  if not lock_cmd then return false, info end

  -- Idle locks show a cancelable fade-to-black warning first; any user input
  -- cancels the warning and the lock sequence.
  if opts.idle then
    local ms = opts.fade_ms or Fade.duration_ms()
    if ms > 0 then
      local cancel_path = S.CACHE .. "/idle-lock-cancel-" .. tostring(os.time()) ..
        "-" .. tostring(math.random(100000, 999999))
      U.mkdir(S.CACHE)
      os.remove(cancel_path)
      local fade_ok = Fade.idle_lock_fade(log, {
        duration_ms = ms,
        cancel_path = cancel_path,
      })
      if fade_ok then
        info.fade_ms = ms
        local steps = math.max(1, math.floor((ms + 60) / 50))
        local canceled = false
        for _ = 1, steps do
          if U.exists(cancel_path) then canceled = true; break end
          os.execute("sleep 0.05")
        end
        if not canceled then canceled = U.exists(cancel_path) end
        os.remove(cancel_path)
        if canceled then
          if log then log("idle lock canceled by user input") end
          info.canceled = true
          return true, info
        end
        if M.locked_hint() == true or gtklock_running() then
          if log then log("lock already active") end
          info.already_locked = true
          return true, info
        end
        if not launch_gtklock(lock_cmd) then
          Fade.clear(log)
          return false, info
        end
        if wait and not M.wait_locked(opts.timeout or 5) then
          Fade.clear(log)
          if log then log("gtklock did not confirm the lock screen") end
          return false, info
        end
        Fade.reveal_lock_fade(log)
        info.reveal_ms = Fade.LOCK_REVEAL_MS
        if log then log("session locked") end
        return true, info
      end
      os.remove(cancel_path)
      if log then log("idle fade unavailable; locking immediately") end
    end
  end

  if log then log("requesting lock fade") end
  local fade_ok, fade_ms = Fade.lock_fade(log, {
    no_fade = no_fade,
    duration_ms = opts.fade_ms or Fade.standard_ms(),
  })
  info.fade_active = fade_ok
  info.fade_ms = fade_ms

  if not launch_gtklock(lock_cmd) then
    if fade_ok then Fade.clear(log) end
    return false, info
  end
  if not wait then return true, info end
  if not M.wait_locked(opts.timeout or 5) then
    if fade_ok then Fade.clear(log) end
    if log then log("gtklock did not confirm the lock screen") end
    return false, info
  end
  if fade_ok then
    Fade.reveal_lock_fade(log)
    info.reveal_ms = Fade.LOCK_REVEAL_MS
  end
  if log then log("session locked") end
  return true, info
end

return M
