-- Sync GNOME Online Accounts accounts, calendar, and contacts into the patched
-- Flectar Mail profile. Flectar asks GOA for live tokens/passwords over D-Bus
-- at runtime and does not copy them into its own storage.
local S = require("signal")
local U = require("signal.util")

local M = {}

function M.binary()
  local installed = S.HOME .. "/.local/bin/flectar-mail"
  if U.exists(installed) then return installed end
  return U.which("flectar-mail")
end

function M.available()
  return M.binary() ~= nil
end

function M.sync()
  local bin = M.binary()
  if not bin then
    return false, "Flectar Mail is not installed"
  end
  local ok, code, out = U.run(U.shell_quote(bin) .. " goa-sync", { log = "/dev/null" })
  local text = U.trim(out or "")
  if not ok then
    if text == "" then
      text = "Flectar Mail GOA sync failed (exit " .. tostring(code) .. ")"
    end
    return false, text:gsub("\r?\n", " · ")
  end
  if text == "" then text = "Flectar Mail GOA sync: complete" end
  return true, text:gsub("\r?\n", " · ")
end

return M
