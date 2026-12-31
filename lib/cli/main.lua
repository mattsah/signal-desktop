-- Top-level `signal-de` command dispatcher.
local S = require("signal")
local C = require("cli.init")

local USAGE = [[
Signal Desktop — custom Debian Wayland desktop

Usage: signal-de <command> [args...]  (short alias: sde)

Commands:
  install [args]   Run the idempotent installer (same as ./signal install)
  update           Pull latest changes, update dependencies, rebuild and reload
  reset            Reset user settings, wallpapers and caches to a fresh state
  reload           Render theme and hot-reload the live session
  theme [preset]   Set accent preset, auto/manual mode or --accent #RRGGBB
  wallpaper        Apply the configured wallpaper (or manage it via wallpapers)
  wallpapers       Open the floating wallpaper selector
  settings         Open Signal Settings (account, theme, windows, apps, network)
  overview         Unified launcher and search (apps, windows, files, actions)
  media            Open the media/volume/output dropdown
  wifi             Open the Wi-Fi dropdown
  bluetooth        Open the Bluetooth dropdown
  calendar         Open the calendar dropdown or sync accounts
  power            Open the power menu
  launch <role>    Launch a default application role
  menu [name]      Open a Fuzzel menu (main|settings|windows|power|network)
  check            Print environment and session diagnostics
  screenshot       Select an area and copy the screenshot
  help             Show this help
]]

local function main(args)
  local cmd = args[1] or "help"
  local rest = {}
  for i = 2, #args do rest[#rest + 1] = args[i] end

  if cmd == "help" or cmd == "-h" or cmd == "--help" then
    io.write(USAGE)
    return
  elseif cmd == "update" then
    C.run_helper("update", rest)
  elseif cmd == "install" or cmd == "remove" or cmd == "purge" or cmd == "reset" then
    local parts = { "exec ", require("signal.util").shell_quote(S.ROOT .. "/signal"),
      " ", cmd }
    for _, a in ipairs(rest) do parts[#parts + 1] = " " .. require("signal.util").shell_quote(a) end
    C.exec(table.concat(parts))
  else
    C.run_helper(cmd, rest)
  end
end

return { main = main, USAGE = USAGE }
