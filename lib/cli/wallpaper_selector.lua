-- `signal-de-wallpapers`: floating wallpaper selector app.
local S = require("signal")
local T = require("signal.theme")
local Auto = require("signal.autotheme")
local R = require("signal.reload")
local UI = require("signal.ui")
local U = require("signal.util")
local Wall = require("signal.wallpaper")

local M = {}

local function apply_wallpaper(path, opts)
  opts = opts or {}
  local current = Wall.expand(T.load_raw().wallpaper)
  if current == path then return false end
  T.set_many({ wallpaper = path })
  local raw = T.load_raw()
  if raw.theme_mode == "auto" then
    local ok_gen, pal, err = pcall(Auto.generate, raw, nil)
    if not ok_gen then
      io.stderr:write("signal-de-wallpapers: auto palette: " .. tostring(pal) .. "\n")
    elseif not pal then
      io.stderr:write("signal-de-wallpapers: auto palette: " .. tostring(err) .. "\n")
    end
  end
  local ok = R.reload(function() end, {
    silent = true,
    fade = opts.fade == true,
    fade_settle = opts.fade_settle or 0.24,
    skip_transition = opts.skip_transition == true,
  })
  if ok then
    pcall(function() require("signal.icon_theme_dynamic").spawn_warm(path) end)
  end
  return true
end

local function spawn_preview(path, done_file)
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return false end
  U.mkdir(S.LOGS)
  if done_file then os.remove(done_file) end
  local log = S.LOGS .. "/wallpaper-preview.log"
  local cmd = "setsid " .. U.shell_quote(bin) ..
    " --preview-apply " .. U.shell_quote(path) ..
    " --done-file " .. U.shell_quote(done_file or (S.CACHE .. "/wallpaper-preview.done")) ..
    " >> " .. U.shell_quote(log) .. " 2>&1 < /dev/null &"
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

local function spawn_prepare(path, done_file)
  local bin = S.ROOT .. "/bin/signal-de-wallpaper"
  if not U.exists(bin) then return false end
  U.mkdir(S.LOGS)
  if done_file then os.remove(done_file) end
  local log = S.LOGS .. "/wallpaper-preview.log"
  local cmd = "setsid " .. U.shell_quote(bin) ..
    " --preview-prepare " .. U.shell_quote(path) ..
    " --done-file " .. U.shell_quote(done_file or (S.CACHE .. "/wallpaper-preview-prepare.done")) ..
    " >> " .. U.shell_quote(log) .. " 2>&1 < /dev/null &"
  local ok = os.execute(cmd)
  return ok == true or ok == 0
end

function M.main(args)
  args = args or {}
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-wallpapers")
      print("  Floating wallpaper deck: [←/→] rotate and preview · [enter]/click confirm center · [+] add · [-] remove · [r]/die random.")
      return
    end
  end
  UI.acquire("wallpapers")
  require("signal.wallpapers").spawn_prepare_pending()
  local ok_gui, gui = pcall(require, "wallpaper_selector.gui")
  if not ok_gui then
    UI.release("wallpapers")
    error(gui)
  end
  local ok_run, action = pcall(gui.run, {
    on_prepare = function(path, done_file)
      return spawn_prepare(path, done_file)
    end,
    on_preview = function(path, done_file)
      return spawn_preview(path, done_file)
    end,
  })
  UI.release("wallpapers")
  if not ok_run then error(action) end
  -- Closing (Enter, Escape, outside click or window close) keeps the selected
  -- wallpaper; live previews already applied it if navigation paused.
  if action and action.kind == "apply" and action.path then
    local current = Wall.expand(T.load_raw().wallpaper)
    if current ~= action.path then
      apply_wallpaper(action.path, { fade = true })
    end
  end
end

return M
