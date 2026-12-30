-- `signal-de-icon-themes`: list, install or package the bundled Signal icon theme.
local I = require("signal.icon_themes")
local Build = require("signal.icon_theme_build")
local C = require("cli.init")

local M = {}

local S = require("signal")
local U = require("signal.util")

local function usage()
  print("Usage: signal-de-icon-themes --list")
  print("       signal-de-icon-themes --install signal|all")
  print("       signal-de-icon-themes --package")
  print("       signal-de-icon-themes --previews")
end

function M.main(args)
  args = args or {}
  local install = nil
  local list = false
  local package = false
  local previews = false
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--help" or a == "-h" then usage(); return end
    if a == "--list" then list = true
    elseif a == "--package" then package = true
    elseif a == "--previews" then previews = true
    elseif a == "--install" then
      install = args[i + 1]
      i = i + 1
      if not install then C.exit_error("signal-de-icon-themes: --install requires a theme", 2) end
    else
      C.exit_error("signal-de-icon-themes: unknown option '" .. a .. "'", 2)
    end
    i = i + 1
  end
  if package then
    local ok, err = Build.package(function(line) print(line); io.flush() end)
    if not ok then
      io.stderr:write("signal-de-icon-themes: " .. tostring(err) .. "\n")
      os.exit(1)
    end
    return
  end
  if previews then
    local cmd = "env SIGNAL_ROOT=" .. U.shell_quote(S.ROOT) ..
      " lua5.3 " .. U.shell_quote(S.ROOT .. "/lib/signal/icon_previews.lua")
    local ok, code, out = U.run(cmd, { log = "/dev/null" })
    if not ok then
      io.stderr:write("signal-de-icon-themes: preview generation failed: " ..
        tostring(out or code) .. "\n")
      os.exit(1)
    end
    io.write(out or "")
    return
  end
  if list or not install then
    for _, opt in ipairs(I.options()) do
      print(string.format("%-22s %-12s %s", opt.value,
        I.available(opt.value) and "installed" or "installable",
        opt.description or opt.label))
    end
    return
  end
  local values
  if install == "all" then
    values = { "signal" }
  else
    values = { install }
  end
  for _, value in ipairs(values) do
    local ok, err = I.install_option(value, function(line) print(line); io.flush() end)
    if not ok then
      io.stderr:write("signal-de-icon-themes: " .. tostring(err) .. "\n")
      os.exit(1)
    end
  end
end

return M
