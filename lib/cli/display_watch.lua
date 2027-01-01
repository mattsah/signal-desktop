-- `signal-de-display-watch`: detect monitor hot-plug/unplug and re-render the
-- desktop (display config, Waybar primary, per-output backdrop) once the
-- output set stabilizes. Niri already repositions outputs itself; this closes
-- the gap for Signal's generated configs.
local S = require("signal")
local U = require("signal.util")

local M = {}

-- A stable signature of the connected outputs, using the same stable identity
-- (make/model/serial, falling back to connector name) that display.lua keys its
-- profiles on. This matters on hot-plug: the connector appears in `outputs`
-- before Niri finishes reading the EDID, so keying on the connector name fired
-- the reload too early (make/model/serial still empty) and the profile lookup
-- missed, rendering auto positions/scales. Keying on the stable name means the
-- signature only settles once the EDID is in, so the reload sees the same
-- identity the saved profile was stored under. Scale/resolution changes are
-- excluded: Settings already reloads after those.
local function signature()
  local ok, _, out = U.run("niri-sde msg --json outputs 2>/dev/null",
    { log = "/dev/null" })
  if not ok or not out or out == "" then return nil end
  local ok_j, Json = pcall(require, "signal.json")
  if not ok_j then return nil end
  local ok_disp, Display = pcall(require, "signal.display")
  if not ok_disp then return nil end
  local ok_d, data = pcall(Json.decode, out)
  if not ok_d or type(data) ~= "table" then return nil end
  local parts = {}
  for _, o in pairs(data) do
    if type(o) == "table" then
      parts[#parts + 1] = Display.stable_name(o)
    end
  end
  table.sort(parts)
  return table.concat(parts, "|")
end

local function reload()
  os.execute("setsid signal-de-reload >/dev/null 2>&1 < /dev/null &")
end

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-display-watch")
      print("  Watch for monitor hot-plug and re-render the desktop on change.")
      return
    end
  end

  local interval = 1
  local stable_for = 1 -- polls before acting
  local last = nil
  local pending = nil
  local stable = 0

  while true do
    local sig = signature()
    if sig and sig ~= "" then
      if last == nil then
        last = sig
      elseif sig ~= last then
        -- Output set changed; remember it and wait for it to stabilize.
        last = sig
        pending = sig
        stable = 1
      elseif pending and sig == pending then
        stable = stable + 1
        if stable >= stable_for then
          reload()
          pending = nil
          stable = 0
        end
      end
    end
    os.execute("sleep " .. tostring(interval))
  end
end

return M
