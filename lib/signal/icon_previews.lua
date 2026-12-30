-- Regenerate the contact-sheet previews in assets/icon-themes/previews/ using
-- the same GdkPixbuf/librsvg rendering path as the desktop. Run via:
--   lua5.3 lib/signal/icon_previews.lua
local root = os.getenv("SIGNAL_ROOT")
if not root then
  local abs = arg and arg[0] and io.popen("readlink -f '" ..
    tostring(arg[0]):gsub("'", "'\\''") .. "'")
  local path = abs and abs:read("*l")
  if abs then abs:close() end
  root = (path or "."):match("^(.*)/lib/signal/icon_previews%.lua$") or "."
end
package.path = root .. "/lib/?.lua;" .. root .. "/lib/?/init.lua;" .. package.path
local lgi = require("lgi")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")
local S = require("signal")
local U = require("signal.util")

local PREVIEW_DIR = S.ROOT .. "/assets/icon-themes/previews"
local ICON_ROOT = S.HOME .. "/.local/share/icons"
local TMP_ROOT = S.CACHE .. "/icon-previews-" .. tostring(os.time())

local function run(cmd)
  local ok, code, out = U.run(cmd, { log = "/dev/null" })
  if not ok then
    error("preview command failed (" .. tostring(code) .. "): " ..
      tostring(out or ""), 0)
  end
  return out or ""
end

local function list_svgs(dir, pattern)
  local find = "find " .. U.shell_quote(dir) ..
    " -maxdepth 1 -type f -name " .. U.shell_quote(pattern or "*.svg") ..
    " 2>/dev/null | sort"
  local ok, _, out = U.run(find, { log = "/dev/null" })
  if not ok or not out then return {} end
  local files = {}
  for line in out:gmatch("[^\n]+") do
    if line ~= "" then files[#files + 1] = line end
  end
  return files
end

local function basename(path)
  return path:match("([^/]+)$") or path
end

local function render_svg(svg, out_png, size)
  local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file_at_size, svg, size, size)
  if not ok or not pb then return false end
  local saved = pcall(function() pb:savev(out_png, "png", {}, {}) end)
  return saved and U.exists(out_png)
end

local function render_set(theme, names, out_dir, size)
  U.mkdir(out_dir)
  local dir = ICON_ROOT .. "/" .. theme .. "/apps/scalable"
  local pngs = {}
  local seen = {}
  if names then
    for _, name in ipairs(names) do
      local svg = dir .. "/" .. name .. ".svg"
      if not U.exists(svg) then
        svg = ICON_ROOT .. "/" .. theme .. "/apps/scalable/" .. name
      end
      if U.exists(svg) and not seen[name] then
        seen[name] = true
        local png = out_dir .. "/" .. name .. ".png"
        if render_svg(svg, png, size) then pngs[#pngs + 1] = png end
      end
    end
  else
    for _, svg in ipairs(list_svgs(dir)) do
      local name = basename(svg):gsub("%.svg$", "")
      local png = out_dir .. "/" .. name .. ".png"
      if render_svg(svg, png, size) then pngs[#pngs + 1] = png end
    end
  end
  return pngs
end

local function quote_list(paths)
  local out = {}
  for _, p in ipairs(paths) do out[#out + 1] = U.shell_quote(p) end
  return table.concat(out, " ")
end

local function montage(paths, out, args)
  if #paths == 0 then return end
  local cmd = "montage " .. args .. " " .. quote_list(paths) .. " " ..
    U.shell_quote(out)
  run(cmd)
end

local function generate_all(theme, out_path, size)
  local dir = TMP_ROOT .. "/all-" .. theme
  local pngs = render_set(theme, nil, dir, size)
  U.mkdir(PREVIEW_DIR)
  montage(pngs, out_path,
    "-background '#1e1b18' -tile 28x -geometry " .. size .. "x" .. size ..
    "+4+4")
end

local function generate_folders(out_path)
  local svgs = list_svgs(ICON_ROOT .. "/Signal-Dynamic-Dark/places/48",
    "folder*.svg")
  local dir = TMP_ROOT .. "/folders"
  U.mkdir(dir)
  local pngs = {}
  for _, svg in ipairs(svgs) do
    local name = basename(svg):gsub("%.svg$", "")
    local png = dir .. "/" .. name .. ".png"
    if render_svg(svg, png, 64) then pngs[#pngs + 1] = png end
  end
  U.mkdir(PREVIEW_DIR)
  montage(pngs, out_path,
    "-background '#1e1b18' -fill '#d6d0c8' -pointsize 10 -label '%t' " ..
    "-tile 10x -geometry 96x84+12+14")
end

local function generate_file_icons(out_path)
  local dir = TMP_ROOT .. "/file-icons"
  U.mkdir(dir)
  local pngs = {}
  local function add_paths(paths)
    for _, svg in ipairs(paths) do
      local name = basename(svg):gsub("%.svg$", "")
      local png = dir .. "/" .. name .. ".png"
      if render_svg(svg, png, 64) then pngs[#pngs + 1] = png end
    end
  end
  add_paths(list_svgs(ICON_ROOT .. "/Signal-Dynamic-Dark/mimetypes/scalable"))
  local places = {}
  for _, svg in ipairs(list_svgs(ICON_ROOT .. "/Signal-Dynamic-Dark/places/48")) do
    if not basename(svg):match("^folder") then places[#places + 1] = svg end
  end
  add_paths(places)
  U.mkdir(PREVIEW_DIR)
  montage(pngs, out_path,
    "-background '#1e1b18' -fill '#d6d0c8' -pointsize 9 -label '%t' " ..
    "-tile 6x -geometry 120x82+8+12")
end

local function generate_compare(out_path)
  local samples = {
    "09BE_EpicGamesLauncher.0", "aegisub", "appimagekit-conky",
    "appimagekit-standards", "app.xemu.xemu", "audacious", "blueradio",
    "burpsuite", "cemu", "chromium", "com.bambulab.BambuStudio",
    "com.github.donadigo", "firefox-esr", "org.gnome.Nautilus",
    "com.discordapp.Discord", "steam", "org.gnome.TextEditor", "vlc",
    "gimp", "org.gnome.Settings",
  }
  local themes = {
    { id = "Signal-Candy-Dark", label = "Signal Dark" },
    { id = "Signal-Candy-Light", label = "Signal Light" },
    { id = "Signal-Dynamic-Dark", label = "Signal Dynamic" },
  }
  local dirs = {}
  for _, theme in ipairs(themes) do
    dirs[theme.id] = TMP_ROOT .. "/compare-" .. theme.id
    U.mkdir(dirs[theme.id])
  end
  local all_pngs = {}
  -- Interleave by row so each row shows the same icon in all three themes.
  for _, name in ipairs(samples) do
    for _, theme in ipairs(themes) do
      local svg = ICON_ROOT .. "/" .. theme.id .. "/apps/scalable/" ..
        name .. ".svg"
      if U.exists(svg) then
        local png = dirs[theme.id] .. "/" .. theme.label .. " · " ..
          name .. ".png"
        if render_svg(svg, png, 64) then all_pngs[#all_pngs + 1] = png end
      end
    end
  end
  U.mkdir(PREVIEW_DIR)
  montage(all_pngs, out_path,
    "-background '#1e1b18' -fill '#d6d0c8' -pointsize 9 -label '%t' " ..
    "-tile 3x -geometry 184x76+8+12")
end

local ok, err = xpcall(function()
  generate_all("Signal-Candy-Dark", PREVIEW_DIR .. "/all-icons.png", 56)
  generate_all("Signal-Dynamic-Dark", PREVIEW_DIR .. "/all-icons-dynamic.png", 56)
  generate_folders(PREVIEW_DIR .. "/folders-48.png")
  generate_file_icons(PREVIEW_DIR .. "/file-icons.png")
  generate_compare(PREVIEW_DIR .. "/compare-themes.png")
  U.rm(TMP_ROOT)
  io.write("previews regenerated in " .. PREVIEW_DIR .. "\n")
end, debug.traceback)
if not ok then
  U.rm(TMP_ROOT)
  io.stderr:write(tostring(err) .. "\n")
  os.exit(1)
end
