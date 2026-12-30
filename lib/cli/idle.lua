-- `signal-de-idle`: run swayidle with Signal's lock/suspend settings.
local S = require("signal")
local U = require("signal.util")
local Idle = require("signal.idle")

local M = {}

local function log(line)
  io.stderr:write("signal-de-idle: " .. line .. "\n")
end

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-idle [--print]")
      print("  Runs swayidle with idle lock, display and suspend timeouts from theme.conf.")
      return
    elseif a == "--print" then
      local cmd, err = Idle.command()
      if not cmd then
        io.stderr:write("signal-de-idle: " .. err .. "\n")
        os.exit(1)
      end
      print(cmd)
      return
    end
  end
  if not Idle.run(log) then os.exit(1) end
end

return M
