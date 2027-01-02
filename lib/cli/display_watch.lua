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
  -- Keep the cross-process outputs cache in sync as soon as hot-plug data is
  -- visible; Display.write_cache_text is a no-op when nothing changed.
  pcall(function() Display.write_cache_text(out, data) end)
  local list = {}
  for _, o in pairs(data) do
    if type(o) == "table" then list[#list + 1] = o end
  end
  return Display.output_signature(list)
end

-- The signature the last-rendered outputs.kdl was built for, or nil when
-- unknown (never rendered, or rendered by a version that predates the sidecar).
local function rendered_signature()
  local ok_disp, Display = pcall(require, "signal.display")
  if not ok_disp then return nil end
  local v = U.read(Display.SIGNATURE_FILE)
  v = v and U.trim(v)
  return (v and v ~= "") and v or nil
end

local function reload()
  os.execute("setsid signal-de-reload --hotplug >/dev/null 2>&1 < /dev/null &")
end

-- Pure state-machine step: advance the watcher one poll. `rendered` is the
-- startup render signature (nil when unknown); it only drives the initial
-- reconcile, so a stale render at daemon start is corrected after the signature
-- stabilizes (same settle as a hot-plug change). Returns true when a reload
-- should fire this poll.
function M.step(state, sig, rendered, stable_for)
  if sig == nil or sig == "" then return false end
  if state.last == nil then
    state.last = sig
    if rendered ~= sig then
      state.pending = sig
      state.stable = 1
    end
    return false
  elseif sig ~= state.last then
    state.last = sig
    state.pending = sig
    state.stable = 1
    return false
  elseif state.pending and sig == state.pending then
    state.stable = state.stable + 1
    if state.stable >= stable_for then
      state.pending = nil
      state.stable = 0
      return true
    end
  end
  return false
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
  local state = { last = nil, pending = nil, stable = 0 }
  local rendered = rendered_signature()

  while true do
    if M.step(state, signature(), rendered, stable_for) then
      reload()
      rendered = nil -- only the startup reconcile reads the render signature
    end
    os.execute("sleep " .. tostring(interval))
  end
end

return M
