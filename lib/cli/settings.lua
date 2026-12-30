-- `signal-de-settings`: launch the GTK3 Signal Settings GUI (Lua + lua-lgi).
local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-settings [about|account|theme|windows|datetime|lockscreen|applications|display|network|bluetooth|power|--smoke-test]")
      print("  GTK3 GUI styled with the Signal palette: About, Account, Theme, Windows, Date & time,")
      print("  Lockscreen, Applications, Display, Network, Bluetooth and Power.")
      return
    end
  end
  local ok, gui = pcall(require, "settings.gui")
  if not ok then
    io.stderr:write("signal-de-settings: GTK GUI requires Lua 5.3 + lua-lgi (run ./signal install)\n")
    io.stderr:write(tostring(gui) .. "\n")
    os.exit(1)
  end
  local ok_run, err = pcall(gui.run, args)
  if not ok_run then
    io.stderr:write("signal-de-settings: " .. tostring(err) .. "\n")
    os.exit(1)
  end
end

return M
