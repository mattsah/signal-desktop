-- Signal Desktop — core namespace and paths.
local M = {}

local source = debug.getinfo(1, "S").source:gsub("^@", "")
if source:sub(1, 1) ~= "/" then
  source = (os.getenv("PWD") or ".") .. "/" .. source
end
local dir = source:match("^(.*)/lib/signal/init%.lua$")
assert(dir, "cannot determine Signal root from " .. tostring(source))
-- Normalize any ".." or "." segments.
local parts = {}
for seg in dir:gmatch("[^/]+") do
  if seg == ".." then parts[#parts] = nil
  elseif seg ~= "." and seg ~= "" then parts[#parts + 1] = seg end
end
M.ROOT = "/" .. table.concat(parts, "/")
-- Resolve the git-derived version lazily: most GUI processes never display it,
-- and spawning git on every launch was pure startup overhead.
setmetatable(M, {
  __index = function(t, key)
    if key == "VERSION" then
      local value = require("signal.version").detect(t.ROOT)
      rawset(t, key, value)
      return value
    end
  end,
})

local home = os.getenv("HOME") or "/root"
M.HOME = home
M.CACHE = home .. "/.cache/signal-de"
M.DEPS = M.CACHE .. "/deps"
M.LOGS = M.CACHE .. "/logs"
M.CONFIG_HOME = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
M.DATA_HOME = os.getenv("XDG_DATA_HOME") or (home .. "/.local/share")
M.LOCAL_BIN = home .. "/.local/bin"
M.THEMES_DIR = M.DATA_HOME .. "/themes"
-- User-owned runtime configuration. The source tree stays read-only.
M.USER_CONFIG = M.CONFIG_HOME .. "/signal-de"
M.THEME_CONF = M.USER_CONFIG .. "/theme.conf"
M.THEME_AUTO = M.USER_CONFIG .. "/theme.auto.conf"
M.THEME_DEFAULT = M.ROOT .. "/theme/theme.conf.default"
M.GREETD_DIR = home .. "/.signal-de-login-bg/greetd"

return M
