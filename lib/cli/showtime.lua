-- `signal-de-showtime`: launch system Showtime with the Signal resize shim
-- preloaded so video loading does not fight Niri's tiled layout.
local S = require("signal")
local U = require("signal.util")
local C = require("cli.init")

local M = {}

function M.command(args, opts)
  opts = opts or {}
  local real = opts.real or "/usr/bin/showtime"
  local lib = opts.lib
  local existing = opts.preload
  local parts = {}
  if lib and lib ~= "" and U.exists(lib) then
    local preload = lib
    if existing and existing ~= "" and not existing:find(lib, 1, true) then
      preload = lib .. ":" .. existing
    end
    parts[1] = "exec env LD_PRELOAD=" .. U.shell_quote(preload) .. " " ..
      U.shell_quote(real)
  else
    parts[1] = "exec " .. U.shell_quote(real)
  end
  for _, a in ipairs(args or {}) do
    parts[#parts + 1] = " " .. U.shell_quote(a)
  end
  return table.concat(parts)
end

function M.main(args)
  local real = "/usr/bin/showtime"
  if not U.exists(real) then
    io.stderr:write("showtime: /usr/bin/showtime is not installed\n")
    os.exit(1)
  end
  local lib = S.HOME .. "/.local/lib/signal-de/showtime-no-resize.so"
  C.exec(M.command(args, {
    real = real,
    lib = lib,
    preload = os.getenv("LD_PRELOAD"),
  }))
end

return M
