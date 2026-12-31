-- Persistent installer choices beyond the recommended-app selection itself:
-- which recommended-app ids the user has already been shown, and whether
-- Firefox theme/media integration was chosen.
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

M.FILE = S.USER_CONFIG .. "/install-choices.json"

local function dedupe(list)
  local seen, out = {}, {}
  for _, item in ipairs(list or {}) do
    item = tostring(item or "")
    if item ~= "" and not seen[item] then
      seen[item] = true
      out[#out + 1] = item
    end
  end
  return out
end

local function role_has_firefox()
  local Rec = require("signal.recommended_apps")
  if Rec.is_selected("firefox-esr") then return "Firefox ESR" end
  local Apps = require("signal.apps")
  local preferred = Apps.get("browser")
  if preferred then
    local kind = require("signal.firefox").browser_kind(preferred)
    if kind and kind.kind == "firefox" then return kind.name or "Firefox" end
  end
  if Apps.find("firefox-esr.desktop") then return "Firefox ESR" end
  if Apps.find("firefox.desktop") then return "Firefox" end
  return nil
end

function M.load()
  local text = U.read(M.FILE)
  if text and text ~= "" then
    local ok, data = pcall(function() return Json.decode(text) end)
    if ok and type(data) == "table" then
      local browser = nil
      if type(data.browser_integration) == "boolean" then
        browser = data.browser_integration
      end
      return {
        seen_apps = dedupe(data.seen_apps or {}),
        browser_integration = browser,
      }
    end
  end
  -- Migration: an existing selection file means the user has already been
  -- shown the current catalog; only future additions should prompt them.
  local Rec = require("signal.recommended_apps")
  local seen = {}
  if U.exists(Rec.SELECTION_FILE) then
    for _, id in ipairs(Rec.all_ids()) do seen[#seen + 1] = id end
  end
  return { seen_apps = seen, browser_integration = nil }
end

function M.save(data, opts)
  opts = opts or {}
  if opts.dry_run then return true end
  U.mkdir(S.USER_CONFIG)
  local browser = nil
  if data and type(data.browser_integration) == "boolean" then
    browser = data.browser_integration
  end
  local state = {
    seen_apps = dedupe(data and data.seen_apps or {}),
    browser_integration = browser,
  }
  local ok, encoded = pcall(function() return Json.encode(state) end)
  if not ok then return false end
  return U.write(M.FILE, encoded .. "\n") == true
end

function M.mark_seen(ids, opts)
  local state = M.load()
  local merged = {}
  for _, id in ipairs(state.seen_apps or {}) do merged[#merged + 1] = id end
  for _, id in ipairs(ids or {}) do merged[#merged + 1] = id end
  state.seen_apps = dedupe(merged)
  M.save(state, opts)
  return state
end

function M.set_browser_integration(value, opts)
  local state = M.load()
  state.browser_integration = value and true or false
  M.save(state, opts)
  return state
end

function M.new_app_ids()
  local Rec = require("signal.recommended_apps")
  local state = M.load()
  local seen = {}
  for _, id in ipairs(state.seen_apps or {}) do seen[id] = true end
  local out = {}
  for _, id in ipairs(Rec.all_ids()) do
    if Rec.BY_ID[id] and not seen[id] then out[#out + 1] = id end
  end
  return out
end

function M.browser_target()
  return role_has_firefox()
end

-- Save decisions made in a GUI/update dialog: seed selected new apps, mark all
-- shown new ids as seen (so declined ones are not asked again), and persist
-- the browser integration choice if one was asked.
function M.apply_decisions(opts)
  opts = opts or {}
  if opts.selected ~= nil then
    require("signal.recommended_apps").save_selection(opts.selected)
  end
  if opts.shown_new_ids and #opts.shown_new_ids > 0 then
    M.mark_seen(opts.shown_new_ids)
  end
  if opts.browser_integration ~= nil then
    M.set_browser_integration(opts.browser_integration)
  end
end

return M
