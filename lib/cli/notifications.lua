-- `signal-de-notifications`: background calendar/battery notification daemon.
local S = require("signal")
local U = require("signal.util")

local M = {}

local function usage()
  print("Usage: signal-de-notifications [--daemon | --check | --status]")
  print("  Maintains calendar event reminders and low-battery notifications.")
  print("  --check runs one check pass; --status prints settings and state.")
end

function M.main(args)
  args = args or {}
  local mode = nil
  for _, a in ipairs(args) do
    if a == "--daemon" then
      mode = "daemon"
    elseif a == "--check" then
      mode = "check"
    elseif a == "--status" then
      mode = "status"
    elseif a == "--help" or a == "-h" then
      usage()
      return
    else
      io.stderr:write("signal-de-notifications: unknown option " ..
        tostring(a) .. "\n")
      os.exit(2)
    end
  end
  local N = require("signal.notifications")
  if mode == "daemon" then
    N.run_daemon()
    return
  elseif mode == "check" then
    local sent, battery, fs_sent, mem_sent, thermal_sent, update_sent,
      reboot_sent, build_sent = N.tick()
    print("calendar notifications: " .. tostring(sent) ..
      " · battery notification: " .. tostring(battery) ..
      " · filesystem notifications: " .. tostring(fs_sent))
    print("memory notification: " .. tostring(mem_sent) ..
      " · thermal notification: " .. tostring(thermal_sent) ..
      " · update notification: " .. tostring(update_sent) ..
      " · restart notification: " .. tostring(reboot_sent) ..
      " · build notification: " .. tostring(build_sent))
    return
  end
  local raw = require("signal.theme").load_raw()
  local settings = N.settings(raw)
  local state = N.load_state()
  local count, fs_count, inode_count = 0, 0, 0
  for _ in pairs(state.calendar_notified) do count = count + 1 end
  for _ in pairs(state.filesystem_notified) do fs_count = fs_count + 1 end
  for _ in pairs(state.inode_notified) do inode_count = inode_count + 1 end
  print("calendar reminders: " .. (settings.calendar_enabled and "on" or "off") ..
    " (" .. tostring(settings.calendar_lead) .. " min before)")
  print("battery alert: " .. (settings.battery_enabled and "on" or "off") ..
    " (at " .. tostring(settings.battery_threshold) .. "%)" ..
    " · full alert: " .. (settings.battery_full_enabled and "on" or "off"))
  print("disk-space alert: " .. (settings.filesystem_enabled and "on" or "off") ..
    " (at " .. tostring(settings.filesystem_threshold) .. "%, inodes " ..
    tostring(settings.filesystem_inode_threshold) .. "%)")
  print("memory alert: " .. (settings.memory_enabled and "on" or "off") ..
    " (at " .. tostring(settings.memory_threshold) .. "%)")
  print("thermal alert: " .. (settings.thermal_enabled and "on" or "off") ..
    " (at " .. tostring(settings.thermal_threshold) .. "°C)")
  print("updates alert: " .. (settings.updates_enabled and "on" or "off") ..
    " · restart alert: " .. (settings.reboot_enabled and "on" or "off") ..
    " · build alert: " .. (settings.build_enabled and "on" or "off"))
  print("do not disturb: " .. (N.dnd_enabled() and "on (suppressing)" or "off"))
  print("notified events/filesystems/inodes remembered: " ..
    tostring(count) .. "/" .. tostring(fs_count) .. "/" .. tostring(inode_count))
  print("low battery latched: " .. tostring(state.battery_low_notified == true) ..
    " · full battery latched: " .. tostring(state.battery_full_notified == true))
  print("memory latched: " .. tostring(state.memory_notified == true) ..
    " · thermal latched: " .. tostring(state.thermal_notified == true))
  print("daemon running: " .. tostring(N.run_daemon ~= nil and
    (U.read(N.PID_FILE) or ""):match("^%s*%d+") ~= nil))
end

return M
