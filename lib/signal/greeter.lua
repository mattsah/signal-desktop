-- Login greeter resolver: resolve `(selected user, live outputs) -> theme +
-- display config`. Pure resolution functions are exposed for fixture tests; the
-- side-effectful apply lives in cli.greeter_apply.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.DEFAULT_DIR = "/usr/share/signal-de/greetd-default"

-- Pure: a user's home from passwd text (fixture-testable).
function M.home_for_from(passwd_text, user)
  for line in (passwd_text or ""):gmatch("[^\n]+") do
    local name, _, _, _, _, home =
      line:match("^([^:]*):([^:]*):([^:]*):([^:]*):([^:]*):([^:]*)")
    if name == user then return home end
  end
  return nil
end

function M.home_for(user)
  local _, _, out = U.run("getent passwd " .. U.shell_quote(user), { log = "/dev/null" })
  return M.home_for_from(out, user)
end

-- Pure: the staging dir for a home, or nil when it has no greeter files
-- (never installed, or unreadable — both collapse to the default).
function M.staging_dir_for(home)
  if not home or home == "" then return nil end
  local dir = home .. "/.signal-de-login-bg/greetd"
  if U.exists(dir .. "/regreet.css") then return dir end
  return nil
end

function M.user_staging_dir(user)
  return M.staging_dir_for(M.home_for(user))
end

-- Pure: the theme source dir (user staging, else the default bundle).
function M.theme_dir_for(home)
  return M.staging_dir_for(home) or M.DEFAULT_DIR
end

function M.theme_dir(user)
  return M.theme_dir_for(M.home_for(user))
end

-- Pure: the greeter output blocks for a stored display_outputs JSON, resolved
-- against the live monitor set (signal.display.render_greeter_blocks does the
-- live query). default_scale is "auto" unless the user staged otherwise.
function M.render_display_blocks(display_json, default_scale)
  return require("signal.display").render_greeter_blocks({
    display_outputs = display_json or "{}",
    default_scale = default_scale or "auto",
  })
end

return M
