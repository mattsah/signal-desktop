-- `signal-de-screenshot`: area screenshot with grim + slurp, saved and copied.
local S = require("signal")
local U = require("signal.util")
local C = require("cli.init")

local M = {}

local function open_image(path)
  if not path or path == "" or not U.exists(path) then return false end
  local ok_apps, Apps = pcall(require, "signal.apps")
  if ok_apps and Apps then
    local id = Apps.get("images")
    if id and Apps.launch_entry(id, { path }) then return true end
  end
  local opener = U.which("xdg-open") or U.which("gio")
  if opener then
    local cmd
    if opener:match("gio$") then
      cmd = U.shell_quote(opener) .. " open " .. U.shell_quote(path)
    else
      cmd = U.shell_quote(opener) .. " " .. U.shell_quote(path)
    end
    U.spawn_detached(cmd)
    return true
  end
  return false
end

-- Clicking the screenshot notification invokes the default action; wait for
-- it in the background and open the saved file in the configured image viewer.
function M.notify_command(file, opts)
  opts = opts or {}
  local notify = opts.notify or "notify-send"
  local open_bin = opts.open_bin or C.helper_path("screenshot")
  local q = U.shell_quote
  return q(notify) ..
    " --app-name=" .. q("Signal") ..
    " --icon=" .. q(file) ..
    " --action=" .. q("default=Open") ..
    " --wait -- " .. q("Signal") .. " " .. q(file) ..
    " 2>/dev/null | { IFS= read -r action; if [ \"$action\" = default ]; then " ..
    q(open_bin) .. " --open " .. q(file) .. " >/dev/null 2>&1; fi; }"
end

function M.main(args)
  if args[1] == "--open" then
    local path = args[2]
    if not path or path == "" then
      C.exit_error("signal-de-screenshot: --open requires a file", 2)
    end
    if not open_image(path) then
      C.exit_error("signal-de-screenshot: could not open " .. tostring(path), 1)
    end
    return
  end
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
  local notify = U.which("notify-send")
  if notify then
    U.spawn_detached("sh -c " .. U.shell_quote(M.notify_command(file, {
      notify = notify,
      open_bin = C.helper_path("screenshot"),
    })))
  end
  print(file)
end

return M
