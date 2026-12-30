-- Seed fresh application configs with Signal's interface font defaults.
-- Existing user configs are never overwritten.
local S = require("signal")
local U = require("signal.util")
local Features = require("signal.features")

local M = {}

local function json_escape(value)
  return tostring(value)
    :gsub("\\", "\\\\")
    :gsub('"', '\\"')
    :gsub("\n", "\\n")
    :gsub("\r", "\\r")
    :gsub("\t", "\\t")
end

function M.seed(opts, log)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local ok, theme = pcall(function() return require("signal.theme").load() end)
  if not ok then theme = {} end
  local font = tostring(theme.font or "Source Sans Pro")
  local font_size = tonumber(theme.font_size) or 12
  local seeded = 0

  if Features.available("manuscript") then
    local path = S.CONFIG_HOME .. "/io.gitlab.ilshat_apps/manuscript.json"
    if not U.exists(path) then
      seeded = seeded + 1
      if dry_run then
        log("would seed Manuscript config: " .. path)
      else
        U.mkdir(path:match("^(.*)/[^/]+$"))
        local text = table.concat({
          "{",
          '  "font_family": "' .. json_escape(font) .. '",',
          '  "font_size": ' .. tostring(math.floor(font_size)) .. ",",
          '  "line_spacing": 6,',
          '  "show_line_numbers": true,',
          '  "wrap_mode": "Word"',
          "}",
          "",
        }, "\n")
        if not U.write(path, text) then
          return false, "cannot write " .. path
        end
        log("seeded Manuscript config: " .. path)
      end
    end
  end

  return true, seeded
end

return M
