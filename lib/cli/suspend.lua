-- `signal-de-suspend`: lock the screen, then suspend the computer.
local S = require("signal")
local U = require("signal.util")

local M = {}

local function log(line)
  io.stderr:write("signal-de-suspend: " .. line .. "\n")
  U.mkdir(S.LOGS)
  local f = io.open(S.LOGS .. "/suspend.log", "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. line .. "\n")
    f:close()
  end
end

function M.main(args)
  local opts = {}
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-suspend [--dry-run] [--no-fade] [--idle]")
      print("  Locks the session, waits for the lock screen, then suspends the computer.")
      return
    elseif a == "--dry-run" then
      opts.dry_run = true
    elseif a == "--no-fade" then
      opts.no_fade = true
    elseif a == "--idle" then
      opts.idle = true
    end
  end
  if not opts.dry_run then log("invoked: " .. table.concat(args or {}, " ")) end
  if not require("signal.suspend").run(log, opts) then os.exit(1) end
end

return M
