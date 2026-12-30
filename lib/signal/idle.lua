-- Idle lock/suspend manager: generates swayidle arguments from theme.conf and
-- keeps the user service in sync. Uses Niri's ext-idle-notify-v1 support.
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local Quick = require("signal.quick")

local M = {}

M.SERVICE = "signal-de-idle.service"
M.ACTIVE_FILE = S.CACHE .. "/idle.active"

function M.resolve_bin()
  local envbin = os.getenv("SIGNAL_SWAYIDLE_BIN")
  if envbin and envbin ~= "" and U.exists(envbin) then return envbin end
  local sysbin = U.which("swayidle")
  if sysbin then return sysbin end
  local cached = S.CACHE .. "/swayidle/usr/bin/swayidle"
  if U.exists(cached) then return cached end
  return nil
end

local function command_path(path)
  if path:match("^[%w%._/%-]+$") then return path end
  return U.shell_quote(path)
end

local function helper(name)
  local path = U.which(name)
  if not path then
    local local_path = S.LOCAL_BIN .. "/" .. name
    path = U.exists(local_path) and local_path or (S.ROOT .. "/bin/" .. name)
  end
  return command_path(path)
end

function M.timeouts(raw)
  raw = raw or T.load_raw()
  local function seconds(value, fallback)
    local n = tonumber(value) or fallback
    return math.max(0, math.floor(n))
  end
  return seconds(raw.lock_timeout, 300),
    seconds(raw.suspend_timeout, 900),
    seconds(raw.dim_timeout, 0),
    seconds(raw.screen_off_timeout, 0)
end

-- Build the argv list for swayidle (`-w` is required so before-sleep waits for
-- the lock to be confirmed before the system sleeps).
function M.args(raw)
  raw = raw or T.load_raw()
  local lock_timeout, suspend_timeout, dim_timeout, screen_off_timeout =
    M.timeouts(raw)
  local lock_cmd = helper("signal-de-lock")
  local idle_lock_cmd = lock_cmd .. " --idle"
  local suspend_cmd = helper("signal-de-suspend")
  local idle_suspend_cmd = suspend_cmd .. " --idle"
  local screen_cmd = helper("signal-de-screen")
  local dim_cmd = screen_cmd .. " --dim"
  local screen_off_cmd = screen_cmd .. " --off"
  local restore_cmd = screen_cmd .. " --restore"
  local before_sleep_cmd = helper("signal-de-lock") .. " --no-fade"
  local lock_before_suspend = tostring(raw.lock_before_suspend or "on") ~= "off"

  local events = {}
  local function add(timeout, cmd, resume, order)
    if timeout and timeout > 0 then
      events[#events + 1] = {
        timeout = timeout, cmd = cmd, resume = resume, order = order,
      }
    end
  end
  if not Quick.keep_awake() then
    add(lock_timeout, idle_lock_cmd, nil, 1)
    add(dim_timeout, dim_cmd, restore_cmd, 2)
    add(screen_off_timeout, screen_off_cmd, restore_cmd, 3)
    add(suspend_timeout, idle_suspend_cmd, nil, 4)
  end
  table.sort(events, function(a, b)
    if a.timeout ~= b.timeout then return a.timeout < b.timeout end
    return a.order < b.order
  end)

  local args = { "-w" }
  for _, event in ipairs(events) do
    args[#args + 1] = "timeout"
    args[#args + 1] = tostring(event.timeout)
    args[#args + 1] = event.cmd
    if event.resume then
      args[#args + 1] = "resume"
      args[#args + 1] = event.resume
    end
  end
  if lock_before_suspend then
    args[#args + 1] = "before-sleep"
    args[#args + 1] = before_sleep_cmd
  end
  args[#args + 1] = "lock"
  args[#args + 1] = lock_cmd
  return args
end

function M.command(raw)
  local bin = M.resolve_bin()
  if not bin then return nil, "swayidle is not installed (run ./signal install)" end
  local parts = { U.shell_quote(bin) }
  for _, a in ipairs(M.args(raw)) do
    parts[#parts + 1] = U.shell_quote(a)
  end
  return table.concat(parts, " ")
end

function M.run(log)
  local cmd, err = M.command()
  if not cmd then
    if log then log(err) end
    return false
  end
  U.mkdir(S.CACHE)
  U.write(M.ACTIVE_FILE, cmd .. "\n")
  local gt = io.open(S.LOGS .. "/idle.log", "a")
  if not gt then
    U.mkdir(S.LOGS)
    gt = io.open(S.LOGS .. "/idle.log", "a")
  end
  if gt then
    gt:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. cmd .. "\n")
    gt:close()
  end
  if log then log("starting: " .. cmd) end
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

function M.restart(log)
  local cmd = M.command()
  local ok = U.run("systemctl --user restart " .. U.shell_quote(M.SERVICE),
    { log = S.LOGS .. "/idle-service.log" })
  if ok then
    if cmd then U.write(M.ACTIVE_FILE, cmd .. "\n") end
    if log then log("restarted " .. M.SERVICE) end
    return true
  end
  -- Fallback for non-systemd / not-yet-installed sessions: replace a
  -- standalone swayidle process with the newly configured one.
  U.run("pkill -x swayidle", { log = "/dev/null" })
  local helper_path = U.which("signal-de-idle") or (S.LOCAL_BIN .. "/signal-de-idle")
  if U.exists(helper_path) then
    U.spawn_detached(U.shell_quote(helper_path))
    if cmd then U.write(M.ACTIVE_FILE, cmd .. "\n") end
    if log then log("restarted standalone idle helper") end
    return true
  end
  if log then log("could not restart idle service") end
  return false
end

-- Restart the idle service only when its generated swayidle command changed.
function M.refresh(log)
  local cmd = M.command()
  if not cmd then return true end
  local active = U.read(M.ACTIVE_FILE)
  if active and U.trim(active) == cmd then return true end
  local service_active = U.run("systemctl --user is-active --quiet " .. U.shell_quote(M.SERVICE),
    { log = "/dev/null" })
  local standalone = U.run("pgrep -x swayidle >/dev/null 2>&1", { log = "/dev/null" })
  if not service_active and not standalone then
    if log then log("idle service is not running; leaving it stopped") end
    return false
  end
  return M.restart(log)
end

return M
