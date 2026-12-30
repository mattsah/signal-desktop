-- Display/output settings: inspects connected Niri outputs and renders
-- per-output config overrides. Settings are stored in theme.conf as a compact
-- JSON map keyed by stable monitor identity (make/model/serial, falling back to
-- connector name), so settings survive connector renumbering.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

M.CACHE_FILE = S.USER_CONFIG .. "/outputs.json"

M.DEFAULTS = {
  scale = "auto",
  mode = "auto",
  transform = "normal",
  vrr = "off",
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

function M.outputs()
  local ok, _, out = U.run("niri-sde msg --json outputs 2>/dev/null", { log = "/dev/null" })
  if ok and out and out ~= "" then
    local data = Json.decode(out)
    if type(data) == "table" then
      U.mkdir(S.USER_CONFIG)
      U.write(M.CACHE_FILE, out)
      return normalize(data), true
    end
  end
  local cached = U.read(M.CACHE_FILE)
  if cached and cached ~= "" then
    local data = Json.decode(cached)
    if type(data) == "table" then return normalize(data), false end
  end
  return {}, false
end

function M.decode_settings(raw)
  raw = raw or require("signal.theme").load_raw()
  local value = raw.display_outputs
  if not value or value == "" then return {} end
  local decoded = Json.decode(value)
  if type(decoded) == "table" then return decoded end
  return {}
end

function M.encode_settings(map)
  if next(map) == nil then return "{}" end
  local sorted = {}
  for key in pairs(map) do sorted[#sorted + 1] = key end
  table.sort(sorted)
  local out = {}
  for _, key in ipairs(sorted) do out[key] = map[key] end
  return Json.encode(out)
end

function M.settings_for(out, raw)
  local stored = M.decode_settings(raw)[out.key] or {}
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
  local map = M.decode_settings(raw)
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
  local updates = { display_outputs = M.encode_settings(map) }
  if field == "scale" and tostring(value) == "auto" and raw.default_scale ~= "auto" then
    updates.default_scale = "auto"
  end
  T.set_many(updates)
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
function M.render_blocks(raw)
  raw = raw or require("signal.theme").load_raw()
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
    local scale = s.scale
    if scale == "auto" then
      if raw.default_scale == "auto" then
        local auto = out and M.auto_scale_for(out) or nil
        if auto and auto ~= 1 then scale = auto end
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
