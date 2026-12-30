-- `signal-de-theme`: select accent preset or raw color, render widgets, reload.
local T = require("signal.theme")
local S = require("signal")
local C = require("cli.init")
local U = require("signal.util")

local M = {}

local function list_presets()
  local names = {}
  for name in pairs(T.PRESETS) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    print(string.format("%-10s %s", name, T.PRESETS[name]))
  end
end

local function show()
  local t = T.load()
  print("theme_mode=" .. t.theme_mode)
  print("appearance=" .. t.appearance)
  print("palette_variant=" .. tostring(t.palette_variant or "default"))
  print("name=" .. t.name)
  print("accent=" .. t.accent)
  print("bg=" .. t.bg)
  if t.auto_error then print("auto_error=" .. tostring(t.auto_error)) end
end

function M.main(args)
  local no_reload = false
  local positional = {}
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--no-reload" then
      no_reload = true
    elseif a == "--list" then
      list_presets(); return
    elseif a == "--show" then
      show(); return
    elseif a == "--accent" then
      local color = args[i + 1]
      if not color or not color:match("^#%x%x%x%x%x%x$") then
        C.exit_error("signal-de-theme: --accent requires #RRGGBB", 2)
      end
      T.set("accent", color)
      T.set("name", "custom")
      i = i + 1
    elseif a:sub(1, 1) == "-" then
      C.exit_error("signal-de-theme: unknown option '" .. a .. "'", 2)
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end

  if #positional > 1 then
    C.exit_error("signal-de-theme: unexpected arguments", 2)
  end
  local will_reload = not no_reload and U.exists(S.ROOT .. "/bin/signal-de-reload")
  if #positional == 1 then
    local ok, err = pcall(T.apply, positional[1], will_reload)
    if not ok then
      io.stderr:write("signal-de-theme: " .. tostring(err) .. "\n")
      list_presets()
      os.exit(2)
    end
  elseif not will_reload then
    T.render()
  end
  show()

  if will_reload then
    -- Let signal-de-reload render and signal terminal/browser clients in one
    -- process so it can detect the generated config changes.
    C.run_helper("reload", { "--theme-only" })
  end
end

return M
