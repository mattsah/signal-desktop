-- `signal-de waybar-window`: JSON line for Waybar's clickable custom/window module.
local U = require("signal.util")

local M = {}

local JQ = [=[
{text: (if . == null then "" else ((.title // "") | if . == "" then (.app_id // "") else . end) end),
 tooltip: "Search and switch between open windows"}
]=]

function M.main(args)
  local p = io.popen("niri-sde msg --json focused-window 2>/dev/null | jq -c " .. U.shell_quote(JQ) .. " 2>/dev/null")
  local out = ""
  if p then
    out = p:read("*a") or ""
    p:close()
  end
  out = out:gsub("[\r\n]+", "")
  if out == "" then
    out = '{"text":"","tooltip":"Search and switch between open windows"}'
  end
  io.write(out, "\n")
end

return M
