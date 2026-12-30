-- Session-only touchpad disable via Niri's optional generated include.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")

local M = {}

function M.parse_udev(text)
  return tostring(text or ""):find("ID_INPUT_TOUCHPAD=1", 1, true) ~= nil
end

function M.available()
  local envbin = os.getenv("SIGNAL_UDEVADM_BIN")
  local bin = (envbin and envbin ~= "" and U.exists(envbin)) and envbin or
    U.which("udevadm")
  if bin then
    local ok, _, out = U.run(U.shell_quote(bin) .. " info --export-db 2>/dev/null",
      { log = "/dev/null" })
    if ok and M.parse_udev(out) then return true end
  end
  local devices = U.read("/proc/bus/input/devices") or ""
  for block in (devices .. "\n\n"):gmatch("(.-)\n\n") do
    local name = block:match('N: Name="([^"]*)"') or ""
    local lower = name:lower()
    if lower:find("touchpad", 1, true) or lower:find("trackpad", 1, true) then
      return true
    end
  end
  return false
end

local function runtime_dir()
  local runtime = os.getenv("XDG_RUNTIME_DIR")
  if runtime and runtime ~= "" then return runtime .. "/signal-de" end
  return S.CACHE
end

function M.target_path()
  return runtime_dir() .. "/niri-touchpad.kdl"
end

function M.link_path()
  return S.CONFIG_HOME .. "/niri/signal-de/quick.kdl"
end

function M.override_kdl()
  return "input {\n    touchpad {\n        off\n    }\n}\n"
end

local function niri_bin()
  local local_bin = S.LOCAL_BIN .. "/niri-sde"
  if U.exists(local_bin) then return local_bin end
  if U.exists(D.NIRI_BIN) then return D.NIRI_BIN end
  return U.which("niri-sde")
end

local function reload_niri()
  local socket = os.getenv("NIRI_SOCKET")
  if not socket or socket == "" then return true end
  local bin = niri_bin()
  if not bin then return true end
  local cfg = S.CONFIG_HOME .. "/niri/config.kdl"
  local ok, _, out = U.run(U.shell_quote(bin) ..
    " msg action load-config-file --path " .. U.shell_quote(cfg),
    { log = "/dev/null" })
  if not ok then return false, U.trim(out or "niri config reload failed") end
  return true
end

function M.set_disabled(disabled, log)
  local target = M.target_path()
  local link = M.link_path()
  if disabled then
    U.mkdir(runtime_dir())
    assert(U.write(target, M.override_kdl()))
    U.mkdir(link:match("^(.*)/[^/]+$"))
    if U.is_link(link) or not U.exists(link) then
      os.remove(link)
    else
      if log then log("refusing to replace non-symlink " .. link) end
      return false, "quick.kdl is not a managed symlink"
    end
    local ok_link = os.execute("ln -sfn " .. U.shell_quote(target) .. " " ..
      U.shell_quote(link))
    if not (ok_link == true or ok_link == 0) then
      return false, "could not create Niri quick override link"
    end
  else
    os.remove(target)
    if U.is_link(link) and U.readlink(link) == target then os.remove(link) end
  end
  local ok_reload, err = reload_niri()
  if not ok_reload then return false, err end
  if log then
    log(disabled and "touchpad disabled" or "touchpad enabled")
  end
  return true
end

return M
