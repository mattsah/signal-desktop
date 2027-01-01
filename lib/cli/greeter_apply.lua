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

  -- The primary monitor's connector name (configured `primary: on`, else the
  -- built-in, else the first output), resolved against the live monitor set.
  -- ReGreet reads this to fullscreen on the user's primary at startup.
  local Display = require("signal.display")
  local primary = Display.primary_output({ display_outputs = display_json or "{}" })
  local primary_name = primary and primary.name or ""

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

  -- Record the resolved config to a _greetd-writable path for diagnostics.
  -- Signal deliberately does NOT reload Niri here: a runtime load-config-file
  -- re-applies the output scale while ReGreet is already fullscreened, which
  -- knocks the window out of fullscreen and draws the compositor border around
  -- it. The primary monitor is chosen by ReGreet itself (built-in preference),
  -- and the primary's scale matches Niri's own DPI-derived default, so a live
  -- reload buys nothing and costs the fullscreen state.
  local out_dir = "/var/lib/regreet"
  if not U.exists(out_dir) then U.mkdir(out_dir) end
  if not U.exists(out_dir) then out_dir = S.HOME end
  local path = out_dir .. "/greeter.niri.kdl"
  assert(U.write(path, content))
  os.execute("chmod 644 " .. U.shell_quote(path) .. " 2>/dev/null")

  -- ReGreet reads this to choose where to fullscreen at startup/user-switch.
  local pn_path = out_dir .. "/primary-name"
  assert(U.write(pn_path, (primary_name or "") .. "\n"))
  os.execute("chmod 644 " .. U.shell_quote(pn_path) .. " 2>/dev/null")

  print("greeter apply: " .. user .. " -> " .. dir ..
    (primary_name ~= "" and (" (primary " .. primary_name .. ")") or ""))
end

return M
