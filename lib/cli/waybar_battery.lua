-- `signal-de-waybar-battery`: JSON line for Waybar's custom battery module.
local Battery = require("signal.battery")
local Json = require("signal.json")

local M = {}

local function xml_escape(text)
  return tostring(text or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
end

M.GLYPHS = {
  charging = "\u{e3e7}",       -- flash_on (lightning bolt)
  full = "\u{e1a4}",           -- battery_full
  alert = "\u{e19c}",          -- battery_alert
  ["0"] = "\u{ebdc}",          -- battery_0_bar
  ["1"] = "\u{ebd9}",
  ["2"] = "\u{ebe0}",
  ["3"] = "\u{ebdd}",
  ["4"] = "\u{ebe2}",
  ["5"] = "\u{ebd4}",
  ["6"] = "\u{ebd2}",          -- battery_6_bar
}

function M.icon(summary)
  if not summary then return M.GLYPHS.full end
  -- A lightning bolt whenever the charger is plugged in (charging, full, or
  -- "not charging" at 100%), and a battery-level icon only when unplugged.
  if summary.plugged then return M.GLYPHS.charging end
  local pct = tonumber(summary.capacity) or 0
  if pct <= 5 then return M.GLYPHS.alert end
  if pct <= 10 then return M.GLYPHS["0"] end
  if pct <= 25 then return M.GLYPHS["1"] end
  if pct <= 40 then return M.GLYPHS["2"] end
  if pct <= 55 then return M.GLYPHS["3"] end
  if pct <= 70 then return M.GLYPHS["4"] end
  if pct <= 85 then return M.GLYPHS["5"] end
  return M.GLYPHS["6"]
end

local function eta_line(summary)
  local eta = Battery.format_duration(summary.eta_seconds)
  if summary.charging then
    if eta then return eta .. " until full" end
    return "estimating time to full"
  elseif summary.discharging then
    if eta then return eta .. " remaining" end
    return "estimating time remaining"
  end
  return nil
end

function M.payload(summary, rise)
  if not summary then
    return { text = "", tooltip = "No battery", class = "none" }
  end
  local pct = tonumber(summary.capacity) or 0
  local icon = M.icon(summary)
  local text = string.format(
    '<span font_family="Material Icons" rise="%s">%s</span>\u{2002}%d%%',
    tostring(rise or 0), icon, pct)
  local status = tostring(summary.status or ""):lower()
  local lines = {}
  local eta = eta_line(summary)
  if summary.charging then
    lines[#lines + 1] = tostring(pct) .. "% · Charging" ..
      (eta and (" · " .. eta) or "")
  elseif summary.discharging then
    lines[#lines + 1] = tostring(pct) .. "% · On battery" ..
      (eta and (" · " .. eta) or "")
  elseif summary.charged then
    local label = tostring(pct) .. "% · Full"
    if summary.health and summary.health < 100 then
      label = label .. " · " .. tostring(summary.health) .. "% health"
    end
    lines[#lines + 1] = label
  else
    lines[#lines + 1] = tostring(pct) .. "% · " .. Battery.status_text(status)
  end
  if summary.batteries and #summary.batteries > 1 then
    for _, battery in ipairs(summary.batteries) do
      local line = battery.display_name .. " · " .. tostring(battery.capacity) ..
        "% · " .. Battery.status_text(battery.status)
      local line_eta = eta_line(battery)
      if line_eta then line = line .. " · " .. line_eta end
      lines[#lines + 1] = line
    end
  end
  local class = "discharging"
  if summary.charging then
    class = "charging"
  elseif summary.full or status == "full" then
    class = "full"
  elseif summary.plugged then
    class = "plugged"
  elseif pct <= 15 then
    class = "critical"
  elseif pct <= 30 then
    class = "warning"
  end
  return {
    text = text,
    tooltip = xml_escape(table.concat(lines, "\n")),
    class = class,
  }
end

function M.main(args)
  args = args or {}
  if args[1] == "--help" or args[1] == "-h" then
    print("Usage: signal-de-waybar-battery [--available]")
    print("  Emits the Waybar battery JSON payload, or checks for a laptop battery.")
    return
  end
  if args[1] == "--available" then
    os.exit(Battery.available() and 0 or 1)
  end
  local list = Battery.batteries()
  local summary = Battery.summary(list)
  local raw = require("signal.theme").load_raw()
  local font_px = (tonumber(raw.font_size) or 12) * 96 / 72
  local rise = -math.floor(font_px * 0.225 * 1024 + 0.5)
  io.write(Json.encode(M.payload(summary, rise)), "\n")
end

return M
