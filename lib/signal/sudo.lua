-- Installer sudo credentials: captures the password once with a masked inline
-- prompt, stores it briefly in a user-private file, and lets sudo -A askpass
-- use it for every privileged command instead of showing raw sudo prompts.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.ASKPASS = S.ROOT .. "/bin/signal-de-sudo-askpass"

-- Passfiles created by this process. cleanup() removes only these by default so
-- an unrelated process (dry-run, tests, uninstaller) cannot delete a password
-- file owned by an active Settings update in the shared runtime directory.
local created = {}

function M.password_file()
  local dir = os.getenv("XDG_RUNTIME_DIR")
  if dir and dir ~= "" then
    return dir .. "/signal-de-sudo-password"
  end
  return S.CACHE .. "/sudo-password"
end

function M.available()
  local askpass = os.getenv("SUDO_ASKPASS")
  local passfile = os.getenv("SIGNAL_SUDO_PASSWORD_FILE")
  return askpass ~= nil and askpass ~= "" and passfile ~= nil and passfile ~= "" and
    U.exists(passfile)
end

-- Prefix to put in shell command strings before `sudo ...`.
function M.prefix()
  if M.available() then return "sudo -A " end
  return "sudo "
end

function M.env_prefix(passfile, askpass)
  return "SUDO_ASKPASS=" .. U.shell_quote(askpass or M.ASKPASS) ..
    " SIGNAL_SUDO_PASSWORD_FILE=" .. U.shell_quote(passfile) .. " "
end

function M.write_password(password, path)
  path = path or M.password_file()
  local parent = path:match("^(.*)/[^/]+$")
  if parent then U.mkdir(parent) end
  -- Create with mode 600 first so io.open preserves the private mode.
  local ok_inst = os.execute("install -m 600 /dev/null " .. U.shell_quote(path) ..
    " >/dev/null 2>&1")
  if not ok_inst then
    return nil, "could not create private sudo password file"
  end
  local ok, err = U.write(path, password or "")
  if not ok then return nil, err end
  os.execute("chmod 600 " .. U.shell_quote(path) .. " 2>/dev/null")
  created[path] = true
  return path
end

function M.verify(path)
  local cmd = M.env_prefix(path) .. "sudo -A -v </dev/null 2>&1"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  return ok == true, out or ""
end

-- Remove one explicit passfile (used by the update process that owns the
-- Settings-provided file) or every passfile created by this process.
function M.cleanup(path)
  if path ~= nil then
    if path ~= "" then os.remove(path) end
    created[path] = nil
    return
  end
  for p in pairs(created) do os.remove(p) end
  created = {}
end

return M
