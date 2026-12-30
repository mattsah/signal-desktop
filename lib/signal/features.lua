-- Pluggable feature availability and optional template/output registration.
-- Settings, theme rendering, and session setup all ask this module instead of
-- duplicating PATH/config-directory checks.
local S = require("signal")
local U = require("signal.util")

local M = {}

local features = {}

local function binary_available(name)
  return U.which(name) ~= nil
    or U.exists("/usr/local/bin/" .. name)
    or U.exists(S.LOCAL_BIN .. "/" .. name)
end

function M.binary_available(name)
  return binary_available(name)
end

-- Register or override a feature detector. A spec may contain:
--   binaries = { "name", ... }        executable names or local binaries
--   paths = { "/abs/path", ... }      existing installed paths
--   config_paths = { "/abs/path" }    existing user configuration paths
--   detect = function() -> boolean    extra detector (lazy-loaded as needed)
--   templates = { "config/...tmpl" }  optional theme template sources
--   outputs = { "config/..." }        optional generated theme output keys
-- A bare function is also accepted as a detector.
function M.register(id, spec)
  if type(spec) == "function" then
    features[id] = spec
  elseif type(spec) == "table" and type(features[id]) == "table" then
    -- Overrides keep existing template/output registration unless replaced.
    local merged = {}
    for key, value in pairs(features[id]) do merged[key] = value end
    for key, value in pairs(spec) do merged[key] = value end
    features[id] = merged
  else
    features[id] = spec
  end
  return M
end

M.define = M.register

local function default_features()
  M.register("alacritty", {
    binaries = { "alacritty-sde", "alacritty" },
    paths = { "/usr/local/bin/alacritty-sde" },
    templates = { "config/alacritty/alacritty.toml.tmpl" },
  })
  M.register("foot", {
    binaries = { "foot" },
    templates = { "config/foot/foot.ini.tmpl" },
  })
  M.register("kitty", {
    binaries = { "kitty" },
    paths = { "/usr/local/bin/kitty" },
    config_paths = { S.CONFIG_HOME .. "/kitty/kitty.conf" },
    templates = { "config/kitty/signal-de-theme.conf.tmpl" },
  })
  M.register("starship", {
    binaries = { "starship-sde" },
    paths = { S.LOCAL_BIN .. "/starship-sde" },
    templates = { "config/starship/starship.toml.tmpl" },
  })
  M.register("gimp", {
    binaries = { "gimp" },
    config_paths = { S.CONFIG_HOME .. "/GIMP" },
    templates = { "config/gimp/gimp.css.tmpl" },
  })
  M.register("regreet", {
    binaries = { "regreet-sde", "regreet" },
    paths = { "/usr/local/bin/regreet-sde" },
    templates = {
      "config/greetd/regreet.toml.tmpl",
      "config/greetd/regreet.css.tmpl",
      "config/greetd/niri.kdl.tmpl",
    },
  })
  M.register("gtkgreet", {
    binaries = { "gtkgreet" },
    templates = { "config/greetd/gtkgreet.css.tmpl" },
  })
  M.register("firefox", {
    binaries = { "firefox-esr", "firefox" },
    detect = function()
      if binary_available("firefox-esr") or binary_available("firefox") then return true end
      local ok, profiles = pcall(function() return require("signal.firefox").profiles() end)
      return ok and type(profiles) == "table" and #profiles > 0
    end,
    outputs = { "config/firefox/userChrome.css" },
  })
  M.register("flectar-mail", {
    binaries = { "flectar-mail" },
    paths = { S.LOCAL_BIN .. "/flectar-mail" },
    outputs = { "config/flectar/theme.conf" },
  })
  M.register("manuscript", {
    binaries = { "manuscript" },
    paths = { S.LOCAL_BIN .. "/manuscript" },
    outputs = {
      "config/manuscript/theme.conf",
      "config/manuscript/gtksourceview-signal-dark.xml",
      "config/manuscript/gtksourceview-signal-light.xml",
    },
  })
  M.register("opencode", {
    binaries = { "opencode" },
    paths = { S.HOME .. "/.opencode/bin/opencode" },
  })
end

default_features()

function M.available(id)
  local spec = features[id]
  if not spec then return false end
  if type(spec) == "function" then return spec() == true end
  if type(spec) ~= "table" then return false end
  if spec.detect then return spec.detect() == true end
  for _, name in ipairs(spec.binaries or {}) do
    if binary_available(name) then return true end
  end
  for _, path in ipairs(spec.paths or {}) do
    if U.exists(path) then return true end
  end
  for _, path in ipairs(spec.config_paths or {}) do
    if U.exists(path) then return true end
  end
  return false
end

function M.template_enabled(src_rel)
  for id, spec in pairs(features) do
    if type(spec) == "table" then
      for _, template in ipairs(spec.templates or {}) do
        if template == src_rel then return M.available(id) end
      end
    end
  end
  return true
end

function M.output_enabled(output_key)
  for id, spec in pairs(features) do
    if type(spec) == "table" then
      for _, output in ipairs(spec.outputs or {}) do
        if output == output_key then return M.available(id) end
      end
    end
  end
  return true
end

return M
