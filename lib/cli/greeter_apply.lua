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
  print("Usage: signal-de-greeter-apply [--primary] <user>")
  print("  Resolve and apply the selected user's login display + theme source.")
  print("  --primary  print only the primary monitor's connector name and exit.")
end

function M.main(args)
  local user = ""
  local primary_only = false
  for _, a in ipairs(args or {}) do
    if a == "--primary" then
      primary_only = true
    elseif a == "--help" or a == "-h" then
      usage()
      return
    elseif a:sub(1, 1) ~= "-" then
      user = a
    end
  end
  if user == "" then
    usage()
    return
  end

  local dir = G.theme_dir(user)
  local display_json = U.read(dir .. "/display.json")

  -- The primary monitor's connector name (configured `primary: on`, else the
  -- built-in, else the first output), resolved against the live monitor set.
  local Display = require("signal.display")
  local primary = Display.primary_output({ display_outputs = display_json or "{}" })
  local primary_name = primary and primary.name or ""

  -- `--primary` is the cheap query ReGreet runs synchronously at startup to
  -- decide where to fullscreen; it prints just the connector name.
  if primary_only then
    print(primary_name)
    return
  end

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
    -- Keep the per-user login icon/avatar data dir on XDG_DATA_DIRS; the
    -- template appends the system icon directories.
    login_icon_data_dir = dir:match("^(.*)/greetd$") or (S.HOME .. "/.signal-de-login-bg"),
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
  if U.write(path, content) then
    os.execute("chmod 644 " .. U.shell_quote(path) .. " 2>/dev/null")
  end

  print("greeter apply: " .. user .. " -> " .. dir ..
    (primary_name ~= "" and (" (primary " .. primary_name .. ")") or ""))
end

return M
