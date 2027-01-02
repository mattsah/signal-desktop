-- `signal-de-screenshot`: screen, window or area screenshot saved and copied.
local U = require("signal.util")
local C = require("cli.init")
local Json = require("signal.json")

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

function M.screen_command(file, output, opts)
  opts = opts or {}
  local grim = opts.grim or "grim"
  local parts = { U.shell_quote(grim), "-c" }
  if output and output ~= "" then
    parts[#parts + 1] = "-o"
    parts[#parts + 1] = U.shell_quote(output)
  end
  parts[#parts + 1] = U.shell_quote(file)
  return table.concat(parts, " ")
end

function M.window_command(file, opts)
  opts = opts or {}
  local niri = opts.niri or "niri-sde"
  return U.shell_quote(niri) ..
    " msg action screenshot-window --write-to-disk true --path " ..
    U.shell_quote(file)
end

local function focused_output()
  local ok, _, out = U.run("niri-sde msg --json focused-output 2>/dev/null",
    { log = "/dev/null" })
  if not ok or not out or out == "" then return nil end
  local okd, decoded = pcall(Json.decode, out)
  if okd and type(decoded) == "table" and type(decoded.name) == "string" then
    return decoded.name
  end
  return nil
end

local function niri_screenshot_ids()
  local makoctl = U.which("makoctl")
  local ids = {}
  if not makoctl then return ids end
  local ok, _, out = U.run(U.shell_quote(makoctl) .. " list 2>/dev/null",
    { log = "/dev/null" })
  if not ok or not out then return ids end
  local current
  for line in out:gmatch("[^\n]+") do
    local id, summary = line:match("^Notification (%d+):%s*(.*)$")
    if id then
      current = { id = id, summary = summary, body = "" }
    elseif current then
      current.body = current.body .. "\n" .. line
      if current.summary == "Screenshot captured" and
         current.body:find("App name: niri", 1, true) then
        ids[current.id] = true
      end
    end
  end
  return ids
end

local function dismiss_new_niri_notification(before)
  local makoctl = U.which("makoctl")
  if not makoctl then return false end
  for _ = 1, 20 do
    local ok, _, out = U.run(U.shell_quote(makoctl) .. " list 2>/dev/null",
      { log = "/dev/null" })
    if ok and out then
      local current
      for line in out:gmatch("[^\n]+") do
        local id, summary = line:match("^Notification (%d+):%s*(.*)$")
        if id then
          current = { id = id, summary = summary, body = "" }
        elseif current then
          current.body = current.body .. "\n" .. line
          if not before[current.id] and current.summary == "Screenshot captured" and
             current.body:find("App name: niri", 1, true) then
            U.run(U.shell_quote(makoctl) .. " dismiss -n " .. current.id ..
              " --no-history 2>/dev/null", { log = "/dev/null" })
            return true
          end
        end
      end
    end
    os.execute("sleep 0.05")
  end
  return false
end

local function copy_to_clipboard(file)
  local wl_copy = U.which("wl-copy")
  if not wl_copy then return end
  -- wl-copy keeps serving the clipboard in the background, so run it
  -- detached instead of synchronously (it would otherwise hold our pipe open).
  os.execute("setsid " .. U.shell_quote(wl_copy) .. " < " .. U.shell_quote(file) ..
    " >/dev/null 2>&1 &")
end

local function notify_file(file)
  local notify = U.which("notify-send")
  if not notify then return end
  U.spawn_detached("sh -c " .. U.shell_quote(M.notify_command(file, {
    notify = notify,
    open_bin = C.helper_path("screenshot"),
  })))
end

local function screenshot_file()
  local dir = (os.getenv("HOME") or "/tmp") .. "/Pictures/Screenshots"
  U.mkdir(dir)
  return dir .. "/Signal " .. os.date("%Y-%m-%d %H-%M-%S") .. ".png"
end

local function wait_for_file(path)
  for _ = 1, 100 do
    if U.exists(path) then return true end
    os.execute("sleep 0.05")
  end
  return U.exists(path)
end

local function usage()
  print("Usage: signal-de-screenshot [--screen|--window|--area]")
  print("       signal-de-screenshot --open FILE")
end

function M.main(args)
  local mode = "area"
  if args[1] == "--help" or args[1] == "-h" then
    usage()
    return
  end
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
  if args[1] == "--area" or args[1] == "--screen" or args[1] == "--window" then
    mode = args[1]:sub(3)
    if #args > 1 then
      C.exit_error("signal-de-screenshot: unexpected argument '" .. args[2] .. "'", 2)
    end
  elseif #args > 0 then
    C.exit_error("signal-de-screenshot: unknown option '" .. args[1] .. "'", 2)
  end

  if mode == "screen" then
    local grim = U.which("grim")
    if not grim then
      io.stderr:write("signal-de-screenshot: grim missing; falling back to niri screenshot\n")
      C.exec("niri-sde msg action screenshot-screen")
    end
    local file = screenshot_file()
    local ok, _, out = U.run(M.screen_command(file, focused_output(), { grim = grim }),
      { log = "/dev/null" })
    if not ok then C.exit_error("signal-de-screenshot: grim failed: " .. U.truncate(out, 300)) end
    copy_to_clipboard(file)
    notify_file(file)
    print(file)
    return
  end

  if mode == "window" then
    if not U.which("niri-sde") then
      C.exit_error("signal-de-screenshot: niri-sde missing", 1)
    end
    local file = screenshot_file()
    local before = niri_screenshot_ids()
    local ok, _, out = U.run(M.window_command(file), { log = "/dev/null" })
    if not ok then C.exit_error("signal-de-screenshot: screenshot-window failed: " .. U.truncate(out, 300)) end
    if not wait_for_file(file) then
      C.exit_error("signal-de-screenshot: screenshot file was not written", 1)
    end
    dismiss_new_niri_notification(before)
    notify_file(file)
    print(file)
    return
  end

  local grim, slurp = U.which("grim"), U.which("slurp")
  if not grim or not slurp then
    io.stderr:write("signal-de-screenshot: grim/slurp missing; falling back to niri screenshot UI\n")
    C.exec("niri-sde msg action screenshot")
  end
  local file = screenshot_file()
  local p = io.popen(slurp, "r")
  local region = p and p:read("*l") or nil
  if p then p:close() end
  if not region or region == "" then return end

  local ok, _, out = U.run(grim .. " -g " .. U.shell_quote(region) .. " " .. U.shell_quote(file),
                           { log = "/dev/null" })
  if not ok then C.exit_error("signal-de-screenshot: grim failed: " .. U.truncate(out, 300)) end
  copy_to_clipboard(file)
  notify_file(file)
  print(file)
end

return M
