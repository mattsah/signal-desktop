-- `signal-de-wallpaper`: apply wallpaper (and refresh auto theme + live configs).
local W = require("signal.wallpaper")
local T = require("signal.theme")
local Auto = require("signal.autotheme")
local R = require("signal.reload")
local C = require("cli.init")

local M = {}

local function status()
  local cfg = W.config()
  print("wallpaper=" .. tostring(cfg.path or ""))
  print("mode=" .. tostring(cfg.mode or "fill"))
  local p = io.popen("pgrep -x swaybg 2>/dev/null")
  local running = p and p:read("*l") ~= nil
  if p then p:close() end
  print("running=" .. tostring(running))
end

local function touch(path)
  if path and path ~= "" then
    require("signal.util").write(path, tostring(os.time()) .. "\n")
  end
end

-- Background worker for wallpaper-selector previews: apply the full wallpaper
-- and theme while the selector keeps a loading screen over the desktop.
local function render_lock_reload()
  return R.reload(function(line)
    io.stderr:write("signal-de-wallpaper: " .. tostring(line) .. "\n")
  end, {
    silent = true,
    fade = false,
    skip_transition = true,
    skip_wallpaper = true,
    skip_waybar = true,
    skip_mako = true,
    render_fn = function() return T.render_lock() end,
  })
end

local function apply_preview(path, done_file, target)
  local ok_run, err_run = xpcall(function()
    if target == "lockscreen" then
      local raw = T.load_raw()
      local updates = {
        login_use_desktop = "0",
        login_wallpaper = path,
      }
      if not raw.login_wallpaper_mode or raw.login_wallpaper_mode == "" then
        updates.login_wallpaper_mode = raw.wallpaper_mode or "fill"
      end
      T.set_many(updates)
      local raw2 = T.load_raw()
      pcall(function()
        Auto.palette(path, raw2.appearance or "auto", raw2.palette_variant)
      end)
      render_lock_reload()
      pcall(function()
        require("signal.wallpapers").thumbnail_settings(T.load_raw(), T.load())
      end)
      return
    elseif target == "lockscreen_desktop" then
      T.set_many({ login_use_desktop = "1" })
      render_lock_reload()
      pcall(function()
        require("signal.wallpapers").thumbnail_settings(T.load_raw(), T.load())
      end)
      return
    end
    T.set_many({ wallpaper = path })
    local raw = T.load_raw()
    if raw.theme_mode == "auto" then
      local ok_gen, pal, err = pcall(Auto.generate, raw, nil)
      if not ok_gen then
        io.stderr:write("signal-de-wallpaper: auto palette: " .. tostring(pal) .. "\n")
      elseif not pal then
        io.stderr:write("signal-de-wallpaper: auto palette: " .. tostring(err) .. "\n")
      end
    end
    local ok = R.reload(function(line)
      io.stderr:write("signal-de-wallpaper: " .. tostring(line) .. "\n")
    end, {
      silent = true,
      fade = false,
      skip_transition = true,
      skip_waybar_fade = true,
    })
    if ok then
      pcall(function() require("signal.icon_theme_dynamic").spawn_warm(path) end)
    end
    pcall(function()
      require("signal.wallpapers").thumbnail_settings(T.load_raw(), T.load())
    end)
  end, debug.traceback)
  if not ok_run then
    io.stderr:write("signal-de-wallpaper: preview failed: " .. tostring(err_run) .. "\n")
  end
  touch(done_file)
  if not ok_run then os.exit(1) end
end

-- Background worker for the wallpaper selector's prepare phase: ready every
-- derived cache (palette, login wallpaper, display-size wallpaper,
-- palette icon themes and theme outputs) WITHOUT touching any live config, so
-- the wallpaper/theme swap that follows the fade-out is fast.
local function prepare_preview(path, done_file, target)
  local ok_run, err_run = xpcall(function()
    local raw = T.load_raw()
    if target == "lockscreen" or target == "lockscreen_desktop" then
      local ttheme = {}
      for k, v in pairs(raw) do ttheme[k] = v end
      local lock_path = path
      if target == "lockscreen" then
        ttheme.login_use_desktop = "0"
        ttheme.login_wallpaper = path
        if not ttheme.login_wallpaper_mode or ttheme.login_wallpaper_mode == "" then
          ttheme.login_wallpaper_mode = raw.wallpaper_mode or "fill"
        end
      else
        ttheme.login_use_desktop = "1"
        lock_path = require("signal.wallpaper").expand(raw.wallpaper)
      end
      if lock_path then
        pcall(function()
          Auto.palette(lock_path, raw.appearance or "auto", raw.palette_variant)
        end)
      end
      pcall(function() require("signal.login_bg").prepare(ttheme, nil, ttheme) end)
      pcall(function()
        require("signal.wallpapers").thumbnail_settings(ttheme, T.load())
      end)
      return
    end
    local pal = Auto.palette(path, raw.appearance, raw.palette_variant)
    local ttheme = {}
    for k, v in pairs(raw) do ttheme[k] = v end
    ttheme.wallpaper = path
    if pal then
      if raw.theme_mode == "auto" then
        for _, key in ipairs(T.COLOR_VARS) do
          if pal[key] then ttheme[key] = pal[key] end
        end
      end
      if raw.appearance == "auto" then
        ttheme.appearance = pal.appearance or "dark"
      end
    end
    -- Login/lock wallpaper (uses the target theme's appearance/bg).
    pcall(function() require("signal.login_bg").prepare(ttheme, nil, ttheme) end)
    -- Display-size wallpaper for swaybg (cache filename includes bg color).
    local Wp = require("signal.wallpapers")
    pcall(function()
      Wp.display_image(path, {
        mode = raw.wallpaper_mode or "fill",
        bg = ttheme.bg or raw.bg,
      })
    end)
    pcall(function() T.warm_wallpaper_cache(path, nil) end)
    pcall(function() require("signal.icon_theme_dynamic").warm_wallpaper(path) end)
    -- Warm the tiny Settings Appearance thumbnail previews too.
    pcall(function()
      require("signal.wallpapers").thumbnail_settings(ttheme, ttheme)
    end)
    -- Warm the launcher app cache & icon alias cache so dynamic icons resolve.
    pcall(function() require("signal.apps").visible_entries() end)
  end, debug.traceback)
  if not ok_run then
    io.stderr:write("signal-de-wallpaper: preview prepare failed: " .. tostring(err_run) .. "\n")
  end
  touch(done_file)
  if not ok_run then os.exit(1) end
end

function M.main(args)
  local positional = {}
  local preview_path, done_file = nil, nil
  local preview_target = "desktop"
  local prepare_preview_path = nil
  local prepare_paths = nil
  local prepare_icons = nil
  local prewarm = false
  local thumb_card = nil
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--stop" then
      W.stop()
      return
    elseif a == "--status" then
      status()
      return
    elseif a == "--prepare" then
      prepare_paths = prepare_paths or {}
      local j = i + 1
      while j <= #args and args[j]:sub(1, 1) ~= "-" do
        prepare_paths[#prepare_paths + 1] = args[j]
        j = j + 1
      end
      i = j - 1
    elseif a == "--prewarm" then
      prewarm = true
    elseif a == "--prepare-icons" then
      prepare_icons = prepare_icons or {}
      local j = i + 1
      while j <= #args and args[j]:sub(1, 1) ~= "-" do
        prepare_icons[#prepare_icons + 1] = args[j]
        j = j + 1
      end
      i = j - 1
    elseif a == "--preview-apply" then
      preview_path = args[i + 1]
      i = i + 1
    elseif a == "--preview-prepare" then
      prepare_preview_path = args[i + 1]
      i = i + 1
    elseif a == "--preview-target" then
      preview_target = args[i + 1] or "desktop"
      i = i + 1
    elseif a == "--done-file" then
      done_file = args[i + 1]
      i = i + 1
    elseif a == "--thumb-card" then
      thumb_card = { path = args[i + 1] }
      i = i + 1
    elseif a == "--width" then
      if thumb_card then thumb_card.width = tonumber(args[i + 1]) end
      i = i + 1
    elseif a == "--height" then
      if thumb_card then thumb_card.height = tonumber(args[i + 1]) end
      i = i + 1
    elseif a == "--mode" then
      if thumb_card then thumb_card.mode = args[i + 1] end
      i = i + 1
    elseif a == "--bg" then
      if thumb_card then thumb_card.bg = args[i + 1] end
      i = i + 1
    elseif a == "--screen-width" then
      if thumb_card then thumb_card.screen_w = tonumber(args[i + 1]) end
      i = i + 1
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-wallpaper [image [mode] | --stop | --status | --prepare image... | --prewarm]")
      return
    elseif a:sub(1, 1) == "-" then
      C.exit_error("signal-de-wallpaper: unknown option '" .. a .. "'", 2)
    else
      positional[#positional + 1] = a
    end
    i = i + 1
  end

  if thumb_card then
    if thumb_card.path and thumb_card.width and thumb_card.height then
      require("signal.wallpapers").thumbnail_card(thumb_card.path,
        thumb_card.width, thumb_card.height, thumb_card.mode or "fill",
        thumb_card.bg or "#000000", thumb_card.screen_w or 0)
    end
    return
  end

  if prewarm then
    require("signal.prewarm").run(function(line) print("signal-de-wallpaper: " .. tostring(line)) end)
    return
  end

  if prepare_paths then
    local WP = require("signal.wallpapers")
    -- First make every wallpaper quickly displayable and queue its selected
    -- palette icon variant; theme-cache renders finish afterwards.
    local card_spec = WP.selector_card_spec({})
    for _, p in ipairs(prepare_paths) do
      WP.prepare(p, { skip_theme_cache = true, card_spec = card_spec })
    end
    for _, p in ipairs(prepare_paths) do
      require("signal.theme").warm_wallpaper_cache(p, function(line)
        io.stderr:write("signal-de-wallpaper: " .. tostring(line) .. "\n")
      end)
    end
    return
  end

  if prepare_icons then
    local IconDyn = require("signal.icon_theme_dynamic")
    for _, p in ipairs(prepare_icons) do
      IconDyn.warm_wallpaper(p, function(line) print("signal-de-wallpaper: " .. line) end)
    end
    return
  end

  if prepare_preview_path then
    prepare_preview(prepare_preview_path, done_file, preview_target)
    return
  end

  if preview_path then
    apply_preview(preview_path, done_file, preview_target)
    return
  end

  if #positional > 0 then
    local updates = { wallpaper = positional[1] }
    if positional[2] then updates.wallpaper_mode = positional[2] end
    T.set_many(updates)
  end

  local ok, err = W.start(function(line) print("signal-de-wallpaper: " .. line) end)
  if not ok then
    io.stderr:write("signal-de-wallpaper: " .. tostring(err) .. "\n")
    os.exit(1)
  end

  -- Whenever the wallpaper was explicitly set/changed (or the auto palette is
  -- stale), re-scan it and propagate the refreshed theme to every application.
  local raw = T.load_raw()
  local stale_auto = raw.theme_mode == "auto" and not Auto.is_fresh(raw)
  if #positional > 0 or stale_auto then
    if not R.reload(print, { skip_wallpaper = true }) then os.exit(1) end
  end
end

return M
