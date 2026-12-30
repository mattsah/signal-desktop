-- `signal-de-waybar-bluetooth`: JSON line for Waybar's custom Bluetooth module.
local B = require("signal.bluetooth")
local Json = require("signal.json")

local M = {}

local function xml_escape(text)
  return tostring(text or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
end

-- Pure renderer so the Waybar JSON contract can be fixture-tested.
function M.payload(st, list)
  local text = ""
  local tooltip = "Manage Bluetooth power and paired devices"
  local class = "on"
  if not st.available then
    class = "no-controller"
    tooltip = "BlueZ (bluetoothctl) is not available"
  elseif not st.controller then
    class = "no-controller"
    tooltip = "No Bluetooth controller found"
  elseif not st.powered then
    class = "off"
    tooltip = "Bluetooth is off"
  elseif st.connected_count == 1 then
    class = "connected"
    local name = st.connected_name ~= "" and st.connected_name or "1 device"
    text = "\u{2002}" .. name
    tooltip = "Bluetooth · " .. name
  elseif st.connected_count > 1 then
    class = "connected"
    text = "\u{2002}" .. tostring(st.connected_count) .. " Devices"
    local lines = { "Bluetooth · " .. tostring(st.connected_count) .. " connected" }
    for _, dev in ipairs(list or {}) do
      if dev.connected then
        local line = dev.name ~= "" and dev.name or dev.address
        if dev.battery and dev.battery ~= "" then line = line .. " · " .. dev.battery end
        lines[#lines + 1] = line
      end
    end
    tooltip = table.concat(lines, "\n")
  end
  return {
    text = xml_escape(text),
    tooltip = xml_escape(tooltip),
    class = class,
  }
end

function M.main(args)
  local st = B.status()
  local list = nil
  if st.connected_count > 1 then list = B.devices() end
  io.write(Json.encode(M.payload(st, list)), "\n")
end

return M
