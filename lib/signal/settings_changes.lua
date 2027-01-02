-- Pure value/change tracking helpers for Signal Settings.
--
-- The Settings window routes every configuration edit through a central
-- descriptor table (keys + apply options + Apply-time hooks). These helpers
-- compare current raw values against the window's committed snapshot so
-- reverting a value always clears its pending entry, numeric formatting
-- differences don't look like changes, and Reset can restore the snapshot.
local M = {}

local function trimmed(v)
  return tostring(v or ""):match("^%s*(.-)%s*$") or ""
end

local function numeric_string(v)
  local s = trimmed(v)
  if s:match("^%-?%d+%.?%d*$") or s:match("^%-?%.%d+$") then
    return tonumber(s)
  end
  return nil
end

-- Compare two raw theme.conf values, treating numeric equivalents ("12" and
-- "12.0", "0.95" and "0.950") as equal.
function M.same_value(a, b)
  if a == nil and b == nil then return true end
  if a == nil or b == nil then return false end
  if a == b then return true end
  if tostring(a) == tostring(b) then return true end
  local na, nb = numeric_string(a), numeric_string(b)
  if na ~= nil and nb ~= nil then return na == nb end
  return false
end

-- Whether a setting descriptor differs from the committed snapshot.
function M.dirty(spec, current, baseline)
  if not spec then return false end
  if spec.custom_dirty then return spec.custom_dirty(current, baseline) and true or false end
  for _, key in ipairs(spec.keys or {}) do
    if not M.same_value(current[key], baseline[key]) then return true end
  end
  return false
end

-- Recompute the set of dirty setting ids from the touched ids. Every setting
-- requires explicit Apply now, including hook-only behavior/timing settings.
function M.pending(touched, current, baseline, resolve)
  local out = {}
  for id in pairs(touched or {}) do
    local spec = resolve(id)
    if spec and M.dirty(spec, current, baseline) then
      out[id] = true
    end
  end
  return out
end

return M
