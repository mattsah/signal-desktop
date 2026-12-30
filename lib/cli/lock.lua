-- `signal-de-lock`: Signal-styled lock screen via gtklock (shared login background).
local S = require("signal")
local U = require("signal.util")
local Lock = require("signal.lock")

local M = {}

local function log(line)
  io.stderr:write("signal-de-lock: " .. line .. "\n")
  U.mkdir(S.LOGS)
  local f = io.open(S.LOGS .. "/lock.log", "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. line .. "\n")
    f:close()
  end
end

function M.main(args)
  local opts = {}
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-lock [--dry-run] [--no-fade] [--no-wait] [--idle]")
      print("  Locks the session with gtklock using Signal's palette and shared login background.")
      return
    elseif a == "--dry-run" then
      opts.dry_run = true
    elseif a == "--no-fade" then
      opts.no_fade = true
    elseif a == "--no-wait" then
      opts.wait = false
    elseif a == "--idle" then
      opts.idle = true
    end
  end
  if not opts.dry_run then log("invoked: " .. table.concat(args or {}, " ")) end
  if not Lock.run(log, opts) then
    os.exit(1)
  end
end

return M
