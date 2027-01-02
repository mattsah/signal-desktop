-- Display/output settings: inspects connected Niri outputs and renders
-- per-output config overrides. Settings are stored in theme.conf as a compact
-- JSON map keyed by stable monitor identity (make/model/serial, falling back to
-- connector name), so settings survive connector renumbering.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

M.CACHE_FILE = S.USER_CONFIG .. "/outputs.json"
-- Sidecar written alongside ~/.config/niri/outputs.kdl recording the output-set
-- signature that render was built for. display-watch compares the live signature
-- against it on startup so a stale render (e.g. a monitor unplugged while off)
-- is reconciled at login.
M.SIGNATURE_FILE = S.USER_CONFIG .. "/display-signature"

M.DEFAULTS = {
  scale = "auto",
  mode = "auto",
  transform = "normal",
  vrr = "off",
  -- Logical position "x,y" (Niri scales outputs in logical pixels), or "auto".
  position = "auto",
  -- "off" disables the output (Niri `off`); "on" is the default.
  enabled = "on",
  -- "on" marks this output as primary (Waybar target + Niri focus-at-startup).
  primary = "off",
}

-- Target virtual resolution: 3840x2160 at 125% = 3072x1728. Pick the largest
-- quarter-step scale (1x..3x) that keeps the logical resolution at or above
-- this target, so 4K gets 125%, 5K gets 150%, 8K gets 250%, and 1080p/1440p
-- stay at 100%.
M.TARGET_WIDTH = 3072
M.TARGET_HEIGHT = 1728
M.SCALE_STEPS = { 1, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3 }

function M.auto_scale(width, height)
  local w, h = tonumber(width), tonumber(height)
  if not w or not h or w <= 0 or h <= 0 then return 1 end
  local target_area = M.TARGET_WIDTH * M.TARGET_HEIGHT
  local needed = math.sqrt((w * h) / target_area)
  local chosen = 1
  for _, step in ipairs(M.SCALE_STEPS) do
    if step <= needed + 0.0001 then chosen = step end
  end
  return chosen
end

function M.physical_size(out)
  if type(out) ~= "table" then return nil, nil end
  local idx = tonumber(out.current_mode)
  local mode = nil
  if type(out.modes) == "table" then
    mode = idx and out.modes[idx + 1] or out.modes[1]
  end
  if type(mode) == "table" and tonumber(mode.width) and tonumber(mode.height) then
    return tonumber(mode.width), tonumber(mode.height)
  end
  local logical = type(out.logical) == "table" and out.logical or nil
  if logical and tonumber(logical.width) and tonumber(logical.height) then
    local scale = tonumber(logical.scale) or 1
    return tonumber(logical.width) * scale, tonumber(logical.height) * scale
  end
  return nil, nil
end

function M.auto_scale_for(out)
  local w, h = M.physical_size(out)
  return M.auto_scale(w, h)
end

function M.logical_size(out)
  if type(out) ~= "table" or type(out.logical) ~= "table" then return nil, nil end
  local w, h = tonumber(out.logical.width), tonumber(out.logical.height)
  if w and h and w > 0 and h > 0 then return w, h end
  return nil, nil
end

function M.screen_logical_size()
  local list = M.outputs()
  local w, h
  for _, out in ipairs(list) do
    local lw, lh = M.logical_size(out)
    if lw then w, h = lw, lh; break end
  end
  if not w or not h then
    for _, out in ipairs(list) do
      local pw, ph = M.physical_size(out)
      if pw then w, h = pw, ph; break end
    end
  end
  return w, h
end

-- Logical size of the primary output (the check-marked monitor), falling back
-- to the first connected output's size when none is marked primary. The
-- lock/login background and geometry use this so they render at the primary
-- monitor's size rather than the alphabetically-first output's.
function M.primary_logical_size(raw, opts)
  local out = M.primary_output(raw, opts)
  if not out then return nil, nil end
  local w, h = M.logical_size(out)
  if not w or not h then w, h = M.physical_size(out) end
  return w, h
end

local TRANSFORMS = {
  normal = true, ["90"] = true, ["180"] = true, ["270"] = true,
  flipped = true, ["flipped-90"] = true, ["flipped-180"] = true, ["flipped-270"] = true,
}

local function known(v)
  if v == nil then return nil end
  v = tostring(v)
  if v == "" or v == "Unknown" then return nil end
  return v
end

function M.stable_name(out)
  local make, model, serial = known(out.make), known(out.model), known(out.serial)
  if make and model and serial then
    return make .. " " .. model .. " " .. serial
  end
  return tostring(out.name or "")
end

local function normalize(data)
  local list = {}
  if type(data) ~= "table" then return list end
  for name, v in pairs(data) do
    if type(v) == "table" then
      local out = {}
      for k, val in pairs(v) do out[k] = val end
      out.name = out.name or name
      out.key = M.stable_name(out)
      list[#list + 1] = out
    end
  end
  table.sort(list, function(a, b)
    return tostring(a.name or "") < tostring(b.name or "")
  end)
  return list
end

local outputs_cache = { list = nil, live = false, at = 0 }

-- Persist the Niri outputs snapshot without touching its mtime when unchanged:
-- the theme cache keys on outputs.json metadata, so rewriting identical JSON
-- used to invalidate every rendered theme cache entry on each UI open.
function M.write_cache_text(text, data)
  if not text or text == "" then return false end
  if type(data) ~= "table" then
    local ok, decoded = pcall(Json.decode, text)
    if not ok or type(decoded) ~= "table" then return false end
    data = decoded
  end
  local current = U.read(M.CACHE_FILE)
  if current == text then return false end
  U.mkdir(S.USER_CONFIG)
  local tmp = M.CACHE_FILE .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000))
  if not U.write(tmp, text) then
    os.remove(tmp)
    return false
  end
  if not os.rename(tmp, M.CACHE_FILE) then
    os.remove(tmp)
    return false
  end
  return true
end

function M.read_cache()
  local cached = U.read(M.CACHE_FILE)
  if not cached or cached == "" then return nil end
  local ok, data = pcall(Json.decode, cached)
  if not ok or type(data) ~= "table" then return nil end
  local list = normalize(data)
  if #list == 0 then return nil end
  return list
end

function M.outputs(opts)
  opts = opts or {}
  -- Cache within the current wall-clock second so a single render doesn't
  -- re-query Niri once per output (decode_settings -> profile_key -> outputs).
  if outputs_cache.list and os.time() == outputs_cache.at and
     (outputs_cache.live or opts.cached) then
    return outputs_cache.list, outputs_cache.live
  end
  -- UI geometry only needs the recent snapshot; display.lua keeps the disk
  -- cache current from live queries and display-watch on hot-plug.
  if opts.cached then
    local cached = M.read_cache()
    if cached then
      outputs_cache = { list = cached, live = false, at = os.time() }
      return cached, false
    end
  end
  local ok, _, out = U.run("niri-sde msg --json outputs 2>/dev/null", { log = "/dev/null" })
  local list, live
  if ok and out and out ~= "" then
    local decoded = Json.decode(out)
    if type(decoded) == "table" then
      M.write_cache_text(out, decoded)
      list, live = normalize(decoded), true
    end
  end
  if not list then
    local cached = U.read(M.CACHE_FILE)
    if cached and cached ~= "" then
      local ok_j, data = pcall(Json.decode, cached)
      if ok_j and type(data) == "table" then list, live = normalize(data), false end
    end
  end
  list = list or {}
  outputs_cache = { list = list, live = live == true, at = os.time() }
  return list, live
end

function M.cached_outputs()
  return M.outputs({ cached = true })
end

-- The stable signature of the currently-connected monitor set. Settings are
-- keyed by this profile so a monitor's scale/mode/orientation/position follow
-- the whole configuration and switch when the set changes (e.g. unplugging an
-- external monitor).
function M.profile_key(outputs)
  local names = {}
  for _, out in ipairs(outputs or M.outputs()) do
    names[#names + 1] = out.key
  end
  table.sort(names)
  return table.concat(names, "\t")
end

-- Stable signature of a connected-output list: sorted stable names joined by
-- "|". Used by display-watch and the render sidecar to detect when the rendered
-- outputs.kdl no longer matches the connected monitors. Accepts raw output
-- tables (no .key) or normalized ones; falls back to M.outputs() when omitted.
function M.output_signature(list)
  local names = {}
  for _, out in ipairs(list or M.outputs()) do
    names[#names + 1] = M.stable_name(out)
  end
  table.sort(names)
  return table.concat(names, "|")
end

-- Decode the full per-profile settings map ({ profile -> { monitor -> settings } }),
-- migrating the legacy flat (monitor -> settings) format under the current
-- profile.
function M.decode_profiles(raw, outputs)
  raw = raw or require("signal.theme").load_raw()
  local value = raw.display_outputs
  if not value or value == "" then return {} end
  local decoded = Json.decode(value)
  if type(decoded) ~= "table" then return {} end
  if next(decoded) == nil then return {} end
  local legacy = true
  for _, v in pairs(decoded) do
    if type(v) == "table" then
      for k in pairs(v) do
        if M.DEFAULTS[k] == nil then legacy = false; break end
      end
      if not legacy then break end
    end
  end
  if legacy then
    local profiles = { [M.profile_key(outputs)] = decoded }
    -- Persist the migrated nested format so the legacy settings are frozen under
    -- the profile they were captured for, instead of re-wrapping under whatever
    -- profile is active on each later read (e.g. after an unplug).
    pcall(function()
      local T = require("signal.theme")
      local fresh = T.load_raw()
      if fresh.display_outputs == value then
        T.set_many({ display_outputs = M.encode_profiles(profiles) })
      end
    end)
    return profiles
  end
  return decoded
end

-- Encode the full per-profile settings map (stable key ordering).
function M.encode_profiles(profiles)
  if next(profiles) == nil then return "{}" end
  local ps = {}
  for p in pairs(profiles) do ps[#ps + 1] = p end
  table.sort(ps)
  local out = {}
  for _, p in ipairs(ps) do
    local monitors = profiles[p]
    local ms = {}
    for m in pairs(monitors) do ms[#ms + 1] = m end
    table.sort(ms)
    local mo = {}
    for _, m in ipairs(ms) do mo[m] = monitors[m] end
    out[p] = mo
  end
  return Json.encode(out)
end

-- The current profile's flat per-monitor settings map.
function M.decode_settings(raw, outputs)
  raw = raw or require("signal.theme").load_raw()
  return M.decode_profiles(raw, outputs)[M.profile_key(outputs)] or {}
end

function M.settings_for(out, raw, outputs)
  local stored = M.decode_settings(raw, outputs)[out.key] or {}
  local s = {}
  for key, default in pairs(M.DEFAULTS) do
    local val = stored[key]
    if val == nil or val == "" then val = default end
    s[key] = val
  end
  return s
end

function M.set(out, field, value)
  local T = require("signal.theme")
  local raw = T.load_raw()
  local profiles = M.decode_profiles(raw)
  local pk = M.profile_key()
  local map = profiles[pk] or {}
  profiles[pk] = map
  local key = out.key or M.stable_name(out)
  local cur = M.settings_for(out, raw)
  cur[field] = tostring(value)
  local entry, all_default = {}, true
  for k, default in pairs(M.DEFAULTS) do
    if cur[k] ~= default then
      entry[k] = cur[k]
      all_default = false
    end
  end
  if all_default then map[key] = nil else map[key] = entry end
  local updates = { display_outputs = M.encode_profiles(profiles) }
  if field == "scale" and tostring(value) == "auto" and raw.default_scale ~= "auto" then
    updates.default_scale = "auto"
  end
  T.set_many(updates)
  return true
end

-- Parse a stored "x,y" position into integer logical-pixel coordinates, or nil
-- when unset/auto/unparseable. Niri's `position x=… y=…` takes integers only, so
-- a fractional logical position (which scaled outputs can produce) is rounded to
-- the nearest integer here and everywhere it is consumed.
function M.parse_position(pos)
  if pos == nil or pos == "auto" or pos == "" then return nil end
  local x, y = tostring(pos):match("^(-?%d+%.?%d*)%s*,%s*(-?%d+%.?%d*)$")
  if x and y then
    return math.floor(tonumber(x) + 0.5), math.floor(tonumber(y) + 0.5)
  end
  return nil
end

-- Snap a dragged monitor (lw×lh at (x,y)) into the cell around a reference
-- monitor. The surrounding cells are sized to the dragged monitor itself, so a
-- two-monitor setup forms a 3×3 grid: the reference in the centre, four
-- orthogonal edge cells (valid), and four corner cells (diagonal, rejected).
-- Returns the snapped position, or nil when the centre lands in a corner, the
-- reference's own cell, or outside the 3×3 grid. Pure, so it is unit-testable
-- independent of GTK.
function M.snap_grid(x, y, lw, lh, others)
  local cx = x + lw / 2
  local cy = y + lh / 2
  local function clamp_range(v, lo, hi)
    if lo > hi then return (lo + hi) / 2 end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
  end
  for _, o in ipairs(others) do
    if cy >= o.y and cy < o.y + o.lh then
      -- Centre row: left or right of o.
      if cx >= o.x + o.lw and cx < o.x + o.lw + lw then
        return o.x + o.lw, clamp_range(y, o.y, o.y + o.lh - lh)
      elseif cx >= o.x - lw and cx < o.x then
        return o.x - lw, clamp_range(y, o.y, o.y + o.lh - lh)
      end
    elseif cx >= o.x and cx < o.x + o.lw then
      -- Centre column: above or below o.
      if cy >= o.y + o.lh and cy < o.y + o.lh + lh then
        return clamp_range(x, o.x, o.x + o.lw - lw), o.y + o.lh
      elseif cy >= o.y - lh and cy < o.y then
        return clamp_range(x, o.x, o.x + o.lw - lw), o.y - lh
      end
    end
  end
  return nil
end

-- Logical position ("x,y") configured for an output, or nil when automatic.
function M.position_of(out, raw)
  raw = raw or require("signal.theme").load_raw()
  return M.parse_position(M.settings_for(out, raw).position)
end

function M.enabled(out, raw)
  raw = raw or require("signal.theme").load_raw()
  return M.settings_for(out, raw).enabled ~= "off"
end

function M.primary_of(out, raw)
  raw = raw or require("signal.theme").load_raw()
  return M.settings_for(out, raw).primary == "on"
end

-- The primary output (Waybar target + focus-at-startup). Resolution order:
-- the check-marked configured primary, then the built-in screen (embedded
-- DisplayPort), then the first connected output.
function M.primary_output(raw, opts)
  raw = raw or require("signal.theme").load_raw()
  local outputs = M.outputs(opts)
  for _, out in ipairs(outputs) do
    if M.settings_for(out, raw, outputs).primary == "on" then return out end
  end
  for _, out in ipairs(outputs) do
    if (out.name or ""):match("^eDP") then return out end
  end
  return outputs[1]
end

-- Connected outputs that are not disabled (used for layout and Waybar output).
function M.enabled_outputs(raw)
  raw = raw or require("signal.theme").load_raw()
  local out = {}
  for _, o in ipairs(M.outputs()) do
    if M.enabled(o, raw) then out[#out + 1] = o end
  end
  return out
end

-- Clear every output's explicit position so they auto-place again.
function M.reset_positions()
  local T = require("signal.theme")
  local raw = T.load_raw()
  local profiles = M.decode_profiles(raw)
  local pk = M.profile_key()
  local map = profiles[pk] or {}
  profiles[pk] = map
  for k, entry in pairs(map) do
    if entry and entry.position then
      entry.position = nil
      local all_default = true
      for f, d in pairs(M.DEFAULTS) do
        if (entry[f] or d) ~= d then all_default = false; break end
      end
      if all_default then map[k] = nil end
    end
  end
  T.set_many({ display_outputs = M.encode_profiles(profiles) })
  return true
end

-- Mark one output primary and clear the flag on every other output.
function M.set_primary(out)
  local T = require("signal.theme")
  local raw = T.load_raw()
  local profiles = M.decode_profiles(raw)
  local pk = M.profile_key()
  local map = profiles[pk] or {}
  profiles[pk] = map
  local key = out.key or M.stable_name(out)
  local function prune(k, entry)
    local all_default = true
    for f, d in pairs(M.DEFAULTS) do
      if (entry[f] or d) ~= d then all_default = false; break end
    end
    if all_default then map[k] = nil end
  end
  for k, entry in pairs(map) do
    if entry and entry.primary == "on" and k ~= key then
      entry.primary = "off"
      prune(k, entry)
    end
  end
  local cur = M.settings_for(out, raw)
  cur.primary = "on"
  local entry, all_default = {}, true
  for f, d in pairs(M.DEFAULTS) do
    if cur[f] ~= d then entry[f] = cur[f]; all_default = false end
  end
  if all_default then map[key] = nil else map[key] = entry end
  T.set_many({ display_outputs = M.encode_profiles(profiles) })
  return true
end

function M.format_number(n)
  n = tonumber(n)
  if not n then return "1" end
  return (string.format("%g", n))
end

local function kdl_string(s)
  return '"' .. tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

-- Per-output Niri config blocks (scale/mode/transform/VRR) for the current
-- outputs plus any stored overrides. Shared by the session's outputs.kdl and
-- the greetd compositor so the login screen renders at the same logical
-- resolution and scale as the user session (GTK4 and GTK3 then agree).
function M.render_blocks(raw, opts)
  raw = raw or require("signal.theme").load_raw()
  opts = opts or {}
  -- The greeter never needs the session's spatial arrangement: it renders a
  -- single fullscreen surface on the primary and blacks out the rest, so it
  -- omits `position` (auto-arrange) instead of inheriting stale coordinates.
  local include_position = opts.position ~= false
  local map = M.decode_settings(raw)
  local outputs = M.outputs()
  local seen = {}
  local blocks = {}

  local function emit(key, entry, out)
    entry = entry or {}
    local s = {}
    for k, default in pairs(M.DEFAULTS) do
      s[k] = entry[k] or default
    end
    local lines = {}
    if s.enabled == "off" then
      blocks[#blocks + 1] = "output " .. kdl_string(key) .. " {\n    off\n}"
      return
    end
    if include_position and s.position ~= "auto" then
      local x, y = M.parse_position(s.position)
      if x and y then
        lines[#lines + 1] = "    position x=" .. M.format_number(x) ..
          " y=" .. M.format_number(y)
      end
    end
    if s.primary == "on" then
      lines[#lines + 1] = "    focus-at-startup"
    end
    local scale = s.scale
    if scale == "auto" then
      if raw.default_scale == "auto" then
        -- Resolve auto to the formula's value and emit it even when it is 1,
        -- otherwise Niri falls back to its own DPI-derived default (125% on a
        -- high-DPI 1920 panel) instead of the 100% the formula intends.
        local auto = out and M.auto_scale_for(out) or nil
        if auto then scale = auto end
      end
    end
    if scale ~= "auto" then
      local n = tonumber(scale)
      if n and n > 0 and n <= 10 then
        lines[#lines + 1] = "    scale " .. M.format_number(n)
      end
    end
    if s.mode ~= "auto" and tostring(s.mode):match("^%d+x%d+@%d+%.%d%d%d$") then
      lines[#lines + 1] = "    mode " .. kdl_string(s.mode)
    end
    if TRANSFORMS[s.transform] and s.transform ~= "normal" then
      lines[#lines + 1] = "    transform " .. kdl_string(s.transform)
    end
    if s.vrr == "on" then
      lines[#lines + 1] = "    variable-refresh-rate"
    elseif s.vrr == "on-demand" then
      lines[#lines + 1] = "    variable-refresh-rate on-demand=true"
    end
    if #lines > 0 then
      blocks[#blocks + 1] = "output " .. kdl_string(key) .. " {\n" ..
        table.concat(lines, "\n") .. "\n}"
    end
  end

  for _, out in ipairs(outputs) do
    seen[out.key] = true
    emit(out.key, map[out.key], out)
  end
  for key, entry in pairs(map) do
    if not seen[key] then emit(key, entry) end
  end
  table.sort(blocks)
  if #blocks == 0 then return nil end
  return table.concat(blocks, "\n")
end

-- Greeter output blocks: same scale/mode/transform/primary as the session, but
-- no position (the greeter auto-arranges and never needs the session layout).
function M.render_greeter_blocks(raw)
  return M.render_blocks(raw, { position = false })
end

function M.render_kdl(raw)
  raw = raw or require("signal.theme").load_raw()
  local blocks = M.render_blocks(raw)
  local out = {
    "// Generated by signal-de-theme — edit ~/.config/signal-de/theme.conf instead.",
    "// Per-output display settings (Settings -> Display).",
  }
  if blocks then
    out[#out + 1] = ""
    out[#out + 1] = blocks
  end
  if raw.display_reset_on_resume == "on" then
    out[#out + 1] = ""
    out[#out + 1] = "debug {"
    out[#out + 1] = "    force-disable-connectors-on-resume"
    out[#out + 1] = "}"
  end
  return table.concat(out, "\n") .. "\n"
end

return M
