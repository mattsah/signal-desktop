-- `signal-de-bluetooth`: floating Bluetooth device dropdown opened from Waybar.
local UI = require("signal.ui")

local M = {}

function M.main(args)
  args = args or {}
  local connect_addr = nil
  for i, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-bluetooth [--connect <address> | --daemon]")
      print("  Opens/toggles the Bluetooth device manager (BlueZ via bluetoothctl).")
      print("  --connect connects to a paired device with BlueZ busy-state recovery.")
      print("  --daemon keeps the last-used Bluetooth audio device connected.")
      return
    elseif a == "--connect" then
      connect_addr = args[i + 1]
    elseif a == "--daemon" then
      require("signal.bluetooth_autoconnect").run()
      return
    end
  end
  if connect_addr then
    local B = require("signal.bluetooth")
    local function emit(line)
      print(tostring(line))
      io.stdout:flush()
    end
    local ok, err = B.connect(connect_addr, { log = emit })
    if not ok then
      -- stdout too: the GTK launcher captures wrapper stderr into bluetooth.log.
      emit("Failed to connect: " .. tostring(err))
      os.exit(1)
    end
    print("Connected to " .. tostring(connect_addr))
    return
  end
  -- Clicking the Waybar Bluetooth icon again closes the open dropdown.
  if UI.close("bluetooth") then return end
  -- Query/prime BlueZ before loading lua-lgi/GTK so device info overlaps GTK.
  local B = require("signal.bluetooth")
  local prefetch = B.devices_begin()
  UI.acquire("bluetooth")
  local ok_gui, gui = pcall(require, "bluetooth.gui")
  if not ok_gui then
    B.devices_close(prefetch)
    UI.release("bluetooth")
    error(gui)
  end
  local ok_run, err = pcall(gui.run, { prefetch = prefetch })
  if not ok_run then B.devices_close(prefetch) end
  UI.release("bluetooth")
  if not ok_run then error(err) end
end

return M
