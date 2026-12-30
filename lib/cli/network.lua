-- `signal-de-network`: compatibility alias for Signal Settings → Network.
local S = require("signal")
local U = require("signal.util")

local M = {}

function M.main(args)
  for _, a in ipairs(args or {}) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-network")
      print("  Opens Signal Settings → Network (compatibility alias).")
      return
    end
  end
  local helper = U.which("signal-de-settings") or (S.ROOT .. "/bin/signal-de-settings")
  U.spawn_detached(U.shell_quote(helper) .. " " .. U.shell_quote("network"))
end

return M
