-- `signal-de-greeter-apply <user>`: resolve and apply the selected user's login
-- display config (scale/primary) at login time. Runs inside the greetd Niri
-- compositor (as _greetd), re-rendering the greeter Niri config for the user
-- and reloading the compositor so the greeter follows the selected user's
-- primary. Invoked by the ReGreet patch on user-selection and output-set change.
local S = require("signal")
local U = require("signal.util")
local G = require("signal.greeter")

local M = {}

local function usage()
  print("Usage: signal-de-greeter-apply <user>")
  print("  Resolve and apply the selected user's login display + theme source.")
end

function M.main(args)
  local user = (args and args[1]) or ""
  if user == "" or user == "--help" or user == "-h" then
    usage()
    return
  end

  local dir = G.theme_dir(user)
  local display_json = U.read(dir .. "/display.json")
  local blocks = G.render_display_blocks(display_json, "auto") or ""

  -- Palette background for the greeter compositor (blackout + background), read
  -- from the resolved theme's CSS, falling back to the fixed default.
  local bg = "#121214"
  local css = U.read(dir .. "/regreet.css") or ""
  bg = css:match("background%-color:%s*(#[%x]+)") or bg

  local tmpl = assert(U.read(S.ROOT .. "/config/greetd/niri.kdl.tmpl"),
    "missing greeter niri template")
  local content = U.render(tmpl, {
    bg = bg,
    greeter_outputs_kdl = blocks,
    login_icon_data_dir = "/usr/local/share/icons:/usr/share/icons",
  })

  local path = S.GREETD_DIR .. "/niri.kdl"
  U.mkdir(S.GREETD_DIR)
  assert(U.write(path, content))
  os.execute("chmod 664 " .. U.shell_quote(path) .. " 2>/dev/null")

  U.run("niri-sde msg action load-config-file", { log = "/dev/null" })
  print("greeter apply: " .. user .. " -> " .. dir)
end

return M
