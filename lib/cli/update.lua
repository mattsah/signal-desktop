-- `signal-de-update`: check for, pull, and rebuild Signal updates.
local S = require("signal")
local U = require("signal.util")
local Update = require("signal.update")

local M = {}

local function log(line)
  print(tostring(line))
  io.flush()
end

function M.main(args)
  local mode = nil
  local force = false
  local quiet = false
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-update [--check | --apply | --status] [--force] [--quiet]")
      print("  Checks the git remote, pulls updates, updates dependencies, rebuilds, and")
      print("  reports when a logout is needed.")
      return
    elseif a == "--check" then mode = "check"
    elseif a == "--apply" or a == "--update" then mode = "apply"
    elseif a == "--status" then mode = "status"
    elseif a == "--force" then force = true
    elseif a == "--quiet" then quiet = true
    else
      io.stderr:write("signal-de-update: unknown option '" .. tostring(a) .. "'\n")
      os.exit(2)
    end
  end
  if mode == "status" then
    print(Update.status_text(Update.reconcile_state()))
    return
  end
  if mode == "check" then
    if not force then
      local cached = Update.read_state()
      if cached and cached.checked_at and
         (os.time() - (tonumber(cached.checked_at) or 0)) < Update.CHECK_AGE and
         not cached.phase then
        if not quiet then print(Update.status_text(cached)) end
        return
      end
    end
    Update.reconcile_state()
    local state = Update.check({ log = quiet and function() end or log })
    if not quiet then print(Update.status_text(state)) end
    if state.error and not state.available then os.exit(1) end
    return
  end
  local ok, message = Update.apply(log)
  local passfile = os.getenv("SIGNAL_SUDO_PASSWORD_FILE")
  if passfile and passfile ~= "" then
    pcall(require("signal.sudo").cleanup, passfile)
  end
  if not ok then
    io.stderr:write("signal-de-update: " .. tostring(message) .. "\n")
    os.exit(1)
  end
end

return M
