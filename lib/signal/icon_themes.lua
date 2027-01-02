-- Bundled Signal icon theme. Signal-Candy-Dark/Light and the fixed monochrome
-- Signal-Tray-Dark/Light variants are shipped as a checksummed archive under
-- assets/icon-themes/ and installed user-locally into ~/.local/share/icons.
-- No external icon-theme downloads are required; Settings still offers the
-- icon theme selector for Signal (and any exact theme name the user puts in
-- theme.conf).
local S = require("signal")
local U = require("signal.util")
local Build = require("signal.icon_theme_build")

local M = {}

M.OPTIONS = {
  { value = "signal", label = "Signal",
    description = "Bundled Signal icon theme (default)" },
}

local function user_icons_dir()
  return S.HOME .. "/.local/share/icons"
end

local function theme_installed(name)
  return U.exists("/usr/share/icons/" .. name .. "/index.theme") or
    U.exists(user_icons_dir() .. "/" .. name .. "/index.theme")
end

function M.available(value)
  local key = tostring(value or ""):lower()
  if key == "signal" or key == "signal-candy" then
    return theme_installed(Build.NAMES.dark) and theme_installed(Build.NAMES.light) and
      theme_installed(Build.TRAY_NAMES.dark) and theme_installed(Build.TRAY_NAMES.light)
  end
  return theme_installed(tostring(value or ""))
end

-- Selector entries: Signal plus any icon theme already installed on the system
-- or in the user's icon directory. Nothing is downloaded or installed for the
-- extra entries; they are just selectable when present.
function M.options()
  local out = {}
  for _, opt in ipairs(M.OPTIONS) do out[#out + 1] = opt end
  local seen = {
    signal = true, ["signal-candy"] = true, hicolor = true, locolor = true,
    ["Signal-Candy-Dark"] = true, ["Signal-Candy-Light"] = true,
    ["Signal-Tray-Dark"] = true, ["Signal-Tray-Light"] = true,
    ["Signal-Dynamic-Dark"] = true, ["Signal-Dynamic-Light"] = true,
  }
  local function scan(base)
    local p = io.popen("find " .. U.shell_quote(base) ..
      " -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort")
    if not p then return end
    for dir in p:lines() do
      local name = dir:match("([^/]+)$")
      if name and not seen[name] and U.exists(dir .. "/index.theme") then
        seen[name] = true
        local content = U.read(dir .. "/index.theme") or ""
        local label = content:match("\nName=([^\n]+)") or name
        out[#out + 1] = {
          value = name,
          label = label,
          description = "Installed icon theme",
        }
      end
    end
    p:close()
  end
  scan(user_icons_dir())
  return out
end

local function normalize(value)
  local key = tostring(value or ""):lower()
  if key == "signal-candy" then return "signal" end
  return key
end

function M.install_option(value, log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local key = normalize(value)
  if key == "signal" then
    local ok, err = Build.install_bundle(log, { dry_run = dry_run })
    if ok == nil then
      ok, err = Build.build(log, { dry_run = dry_run })
    end
    return ok, err
  end
  if M.available(value) then
    log("icon theme already installed: " .. tostring(value))
    return true
  end
  return false, "unknown icon theme option: " .. tostring(value)
end

function M.install_all(log, opts)
  opts = opts or {}
  log = log or function() end
  log = log or function() end
  local ok, err = M.install_option("signal", log, opts)
  if not ok then return false, err end
  if not opts.dry_run then
    local base = S.HOME .. "/.local/share/icons"
    pcall(function()
      require("signal.installed").record("icon-themes", {
        kind = "core",
        name = "Signal icon themes",
        version = require("signal.icon_theme_build").version(),
        dirs = {
          base .. "/Signal-Candy-Dark",
          base .. "/Signal-Candy-Light",
          base .. "/Signal-Tray-Dark",
          base .. "/Signal-Tray-Light",
          base .. "/Signal-Dynamic-Dark",
          base .. "/Signal-Dynamic-Light",
        },
      })
    end)
  end
  log("Signal icon theme ready (default)")
  return true
end

return M
