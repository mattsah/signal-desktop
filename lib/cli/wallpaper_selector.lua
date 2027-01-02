-- `signal-de-wallpapers`: floating wallpaper selector app.
local S = require("signal")
local T = require("signal.theme")
local Auto = require("signal.autotheme")
local R = require("signal.reload")
local UI = require("signal.ui")
local U = require("signal.util")
local Wall = require("signal.wallpaper")
local WP = require("signal.wallpapers")

local M = {}

local function apply_selector_action(action)
  local raw = T.load_raw()
  local current_desktop = Wall.expand(raw.wallpaper)
  local want_desktop = action.desktop and WP.expand(action.desktop)
    or current_desktop
  local want_lock = action.lockscreen and WP.expand(action.lockscreen) or nil
  local want_use_desktop = action.use_desktop ~= false
  local updates = {}
  local desktop_changed = want_desktop and current_desktop ~= want_desktop
  if desktop_changed then updates.wallpaper = want_desktop end
  local cur_use = tostring(raw.login_use_desktop or "1") ~= "0"
  local lock_changed = false
  if want_use_desktop ~= cur_use then
    updates.login_use_desktop = want_use_desktop and "1" or "0"
    lock_changed = true
  end
  if not want_use_desktop then
    local cur_lock = raw.login_wallpaper and Wall.expand(raw.login_wallpaper) or ""
    if want_lock and cur_lock ~= want_lock then
      updates.login_wallpaper = want_lock
      lock_changed = true
    end
    if not raw.login_wallpaper_mode or raw.login_wallpaper_mode == "" then
      updates.login_wallpaper_mode = raw.wallpaper_mode or "fill"
    end
  end
  if next(updates) then T.set_many(updates) end
  if desktop_changed then
    local raw2 = T.load_raw()
    if raw2.theme_mode == "auto" then
      local ok_gen, pal, err = pcall(Auto.generate, raw2, nil)
      if not ok_gen then
        io.stderr:write("signal-de-wallpapers: auto palette: " .. tostring(pal) .. "\n")
      elseif not pal then
        io.stderr:write("signal-de-wallpapers: auto palette: " .. tostring(err) .. "\n")
      end
    end
    local ok = R.reload(function() end, {
      silent = true,
      fade = true,
      fade_settle = 0.24,
    })
    if ok then
      pcall(function()
        require("signal.icon_theme_dynamic").spawn_warm(want_desktop)
      end)
    end
    pcall(function()
      WP.thumbnail_settings(T.load_raw(), T.load())
    end)
    return ok
  elseif lock_changed then
    local raw2 = T.load_raw()
    if not want_use_desktop and want_lock then
      pcall(function()
        Auto.palette(want_lock, raw2.appearance or "auto", raw2.palette_variant)
      end)
    end
    local ok = R.reload(function() end, {
      silent = true,
      fade = false,
      skip_transition = true,
      skip_wallpaper = true,
      skip_waybar = true,
      skip_mako = true,
      render_fn = function() return T.render_lock() end,
    })
    pcall(function()
      WP.thumbnail_settings(T.load_raw(), T.load())
    end)
    return ok
  end
  return true
end

local function spawn_preview(path, done_file, target)
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return false end
  U.mkdir(S.LOGS)
  if done_file then os.remove(done_file) end
  local log = S.LOGS .. "/wallpaper-preview.log"
  local cmd = "setsid " .. U.shell_quote(bin) ..
    " --preview-apply " .. U.shell_quote(path) ..
    " --preview-target " .. U.shell_quote(target or "desktop") ..
    " --done-file " .. U.shell_quote(done_file or (S.CACHE .. "/wallpaper-preview.done")) ..
    " >> " .. U.shell_quote(log) .. " 2>&1 < /dev/null &"
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

local function spawn_prepare(path, done_file, target)
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return false end
  U.mkdir(S.LOGS)
  if done_file then os.remove(done_file) end
  local log = S.LOGS .. "/wallpaper-preview.log"
  local cmd = "setsid " .. U.shell_quote(bin) ..
    " --preview-prepare " .. U.shell_quote(path) ..
    " --preview-target " .. U.shell_quote(target or "desktop") ..
    " --done-file " .. U.shell_quote(done_file or (S.CACHE .. "/wallpaper-preview-prepare.done")) ..
    " >> " .. U.shell_quote(log) .. " 2>&1 < /dev/null &"
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function write_result(path, value)
  if not path or path == "" then return end
  local parent = path:match("^(.*)/[^/]+$")
  if parent then U.mkdir(parent) end
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
  if not U.write(tmp, value or "") then
    os.remove(tmp)
    return
  end
  if not os.rename(tmp, path) then os.remove(tmp) end
end

function M.main(args)
  args = args or {}
  local select_only = false
  local result_file = nil
  local pid_file = nil
  local current = nil
  local i = 1
  while i <= #args do
    local a = args[i]
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-wallpapers [--select-only [--current PATH] [--result-file PATH] [--pid-file PATH]]")
      print("  Floating wallpaper deck: Desktop/Lockscreen tabs · [←/→] rotate and preview · [enter]/click confirm center · [+] gallery · [-] remove · [r]/die random · [tab] switch tab.")
      print("  --select-only selects an installed wallpaper without previewing or changing the theme;")
      print("  writes the chosen path to --result-file (empty on cancel) for a caller setting.")
      return
    elseif a == "--select-only" then
      select_only = true
    elseif a == "--current" then
      current = args[i + 1]
      i = i + 1
    elseif a == "--result-file" then
      result_file = args[i + 1]
      i = i + 1
    elseif a == "--pid-file" then
      pid_file = args[i + 1]
      i = i + 1
    end
    i = i + 1
  end
  if select_only then
    if pid_file and pid_file ~= "" then
      write_result(pid_file, tostring(own_pid()) .. "\n")
    end
    -- Do not UI.acquire here: the Settings window that opened this picker must
    -- stay alive behind the selector. Close any full selector instance only.
    pcall(function() UI.close("wallpapers") end)
    local ok_gui, gui = pcall(require, "wallpaper_selector.gui")
    if not ok_gui then
      write_result(result_file, "")
      error(gui)
    end
    local ok_run, action = pcall(gui.run, {
      select_only = true,
      current = current,
    })
    if not ok_run then
      write_result(result_file, "")
      error(action)
    end
    local picked = action and action.kind == "apply" and action.path or ""
    write_result(result_file, picked or "")
    if picked and picked ~= "" then print(picked) end
    return
  end
  UI.acquire("wallpapers")
  require("signal.wallpapers").spawn_prepare_pending()
  local ok_gui, gui = pcall(require, "wallpaper_selector.gui")
  if not ok_gui then
    UI.release("wallpapers")
    error(gui)
  end
  local ok_run, action = pcall(gui.run, {
    on_prepare = function(path, done_file, target)
      return spawn_prepare(path, done_file, target)
    end,
    on_preview = function(path, done_file, target)
      return spawn_preview(path, done_file, target)
    end,
    on_use_desktop = function(use, lock_path)
      local raw = T.load_raw()
      local updates = { login_use_desktop = use and "1" or "0" }
      if not use then
        if lock_path and lock_path ~= "" then
          updates.login_wallpaper = lock_path
        end
        if not raw.login_wallpaper_mode or raw.login_wallpaper_mode == "" then
          updates.login_wallpaper_mode = raw.wallpaper_mode or "fill"
        end
      end
      T.set_many(updates)
      local done = S.CACHE .. "/wallpaper-lock-preview.done"
      local path = use and (Wall.expand(raw.wallpaper) or "")
        or (lock_path or "")
      if path ~= "" then
        spawn_preview(path, done,
          use and "lockscreen_desktop" or "lockscreen")
      end
      return true
    end,
  })
  UI.release("wallpapers")
  if not ok_run then error(action) end
  -- Closing (Enter, Escape, outside click or window close) keeps the selected
  -- desktop/lockscreen state and Use Desktop choice; live previews already
  -- applied navigation changes, so only final differences are written here.
  if action and action.kind == "apply" and
     (action.desktop or action.lockscreen or action.path) then
    if action.path and not action.desktop then
      action.desktop = action.path
    end
    apply_selector_action(action)
  end
end

return M
