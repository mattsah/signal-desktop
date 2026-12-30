-- `signal-de-screenshot`: area screenshot with grim + slurp, saved and copied.
local U = require("signal.util")
local C = require("cli.init")

local M = {}

function M.main(args)
  if #args > 0 then
    C.exit_error("signal-de-screenshot: takes no arguments", 2)
  end
  local grim, slurp = U.which("grim"), U.which("slurp")
  if not grim or not slurp then
    io.stderr:write("signal-de-screenshot: grim/slurp missing; falling back to niri screenshot UI\n")
    C.exec("niri-sde msg action screenshot")
  end

  local dir = (os.getenv("HOME") or "/tmp") .. "/Pictures/Screenshots"
  U.mkdir(dir)
  local file = dir .. "/Signal " .. os.date("%Y-%m-%d %H-%M-%S") .. ".png"

  local p = io.popen(slurp, "r")
  local region = p and p:read("*l") or nil
  if p then p:close() end
  if not region or region == "" then return end

  local ok, _, out = U.run(grim .. " -g " .. U.shell_quote(region) .. " " .. U.shell_quote(file),
                           { log = "/dev/null" })
  if not ok then C.exit_error("signal-de-screenshot: grim failed: " .. U.truncate(out, 300)) end

  local wl_copy = U.which("wl-copy")
  if wl_copy then
    -- wl-copy keeps serving the clipboard in the background, so run it
    -- detached instead of synchronously (it would otherwise hold our pipe open).
    os.execute("setsid " .. U.shell_quote(wl_copy) .. " < " .. U.shell_quote(file) ..
      " >/dev/null 2>&1 &")
  end
  C.notify(file)
  print(file)
end

return M
