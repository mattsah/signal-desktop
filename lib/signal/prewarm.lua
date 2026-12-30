-- Post-login cache warmer: loads the Waybar-fade stack and generates any
-- missing assets for the active wallpaper/theme in the background so the
-- first Settings change feels as fast as the rest.
local S = require("signal")
local U = require("signal.util")

local M = {}

function M.run(log)
  log = log or function() end

  local fade = U.which("signal-de-waybar-fade") or (S.LOCAL_BIN .. "/signal-de-waybar-fade")
  if fade and U.exists(fade) then
    U.run(U.shell_quote(fade) .. " --prewarm", { log = "/dev/null" })
  end
  local grim = U.which("grim")
  if grim then
    U.run(U.shell_quote(grim) .. " -h", { log = "/dev/null" })
  end

  local T = require("signal.theme")
  local raw = T.load_raw()
  local wp = require("signal.wallpaper").expand(raw.wallpaper)
  if wp and U.exists(wp) then
    pcall(function()
      require("signal.autotheme").palette(wp, raw.appearance, raw.palette_variant)
    end)
    pcall(function() T.warm_wallpaper_cache(wp, log) end)
  end

  local ok, t = pcall(T.load)
  if ok and t then
    -- Build the launcher app cache (and semantic icon alias cache) before
    -- installing/reusing the active dynamic icon theme.
    pcall(function() require("signal.apps").visible_entries() end)
    pcall(function() require("signal.icon_theme_dynamic").ensure_active(t, log) end)
    pcall(function() require("signal.login_bg").prepare(t, log) end)
  end

  pcall(function() T.prune_theme_caches(8) end)
  pcall(function() require("signal.file_index").ensure_async({ max_age = 60 }) end)
  pcall(function() require("signal.wallpapers").spawn_prepare_pending() end)
  pcall(function() require("signal.update").maybe_background_check(nil) end)
  log("prewarm complete")
end

return M
