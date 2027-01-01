-- Signal's built-in GUI windows are mutually exclusive: opening one closes
-- any other Signal window (and an earlier copy of itself) first.
local S = require("signal")
local U = require("signal.util")

local M = {}

local DIR = S.CACHE .. "/ui"
local NAMES = { "settings", "overview", "wallpapers", "media", "wifi", "bluetooth", "power", "calendar", "logout", "quick", "battery", "notification-actions" }
local close_fn = nil
local signal_installed = false

local function pidfile(name)
  return DIR .. "/" .. name .. ".pid"
end

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function read_pid(path)
  local text = U.read(path)
  if not text then return nil end
  return tonumber((text or ""):match("^%s*(%d+)"))
end

local function proc_state(pid)
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return nil end
  return stat:match("^%d+ %(.*%) (%a)")
end

local function pid_matches(pid, name)
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find("signal-de-" .. name, 1, true) ~= nil or
    cmd:find("signal-" .. name, 1, true) ~= nil
end

local function alive(pid, name)
  local state = proc_state(pid)
  if not state or state == "Z" then return false end
  return pid_matches(pid, name)
end

local function remove_if_matches(path, pid)
  local cur = read_pid(path)
  if cur == pid then os.remove(path) end
end

local function signal_pid(sig, pid)
  os.execute("kill -" .. sig .. " " .. tostring(pid) .. " >/dev/null 2>&1")
end

local function terminate(entries)
  if #entries == 0 then return end
  for _, entry in ipairs(entries) do
    signal_pid("TERM", entry.pid)
  end
  local remaining = entries
  for _ = 1, 25 do
    if #remaining == 0 then break end
    os.execute("sleep 0.02")
    local next_remaining = {}
    for _, entry in ipairs(remaining) do
      if alive(entry.pid, entry.name) then
        next_remaining[#next_remaining + 1] = entry
      else
        remove_if_matches(entry.file, entry.pid)
      end
    end
    remaining = next_remaining
  end
  if #remaining > 0 then
    for _, entry in ipairs(remaining) do
      signal_pid("KILL", entry.pid)
    end
    os.execute("sleep 0.02")
    for _, entry in ipairs(remaining) do
      remove_if_matches(entry.file, entry.pid)
    end
  end
end

-- Close every registered Signal window (including any earlier instance of
-- `name`), wait for it to exit, then register the current process.
function M.acquire(name)
  U.mkdir(DIR)
  local self_pid = own_pid()
  local entries = {}
  for _, n in ipairs(NAMES) do
    local file = pidfile(n)
    local pid = read_pid(file)
    if pid and pid ~= self_pid then
      if alive(pid, n) then
        entries[#entries + 1] = { name = n, pid = pid, file = file }
      else
        remove_if_matches(file, pid)
      end
    end
  end
  terminate(entries)
  U.write(pidfile(name), tostring(self_pid) .. "\n")
  return true
end

function M.release(name)
  local file = pidfile(name)
  local pid = read_pid(file)
  if pid and pid == own_pid() then
    os.remove(file)
    return true
  end
  return false
end

-- Close one specific Signal window (used by `signal-de-overview --close`).
function M.close(name)
  local file = pidfile(name)
  local pid = read_pid(file)
  if not pid then return false end
  if pid ~= own_pid() and alive(pid, name) then
    terminate({ { name = name, pid = pid, file = file } })
  else
    remove_if_matches(file, pid)
  end
  return true
end

-- GTK containers marked no_show_all ignore show_all(), including explicit
-- calls on themselves. Temporarily clear the flag so a hidden section can be
-- revealed on demand, then restore it so later parent show_all() calls do not
-- reveal it again.
function M.reveal(widget)
  if not widget then return false end
  widget:set_no_show_all(false)
  widget:show_all()
  widget:set_no_show_all(true)
  return true
end

-- Ask GLib's main loop to run `fn` when another Signal app closes this one.
function M.on_close(fn)
  close_fn = fn
  if signal_installed then return end
  signal_installed = true
  local ok, lgi = pcall(require, "lgi")
  if not ok then return end
  local GLib = lgi.require("GLib", "2.0")
  local function handler()
    local f = close_fn
    if f then
      local ok_call, err = pcall(f)
      if not ok_call then
        io.stderr:write("signal-ui: close handler failed: " .. tostring(err) .. "\n")
      end
    end
    return false
  end
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, handler)
  GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 2, handler)
end

-- Shared width for the right-anchored floating dropdown panels (Wi-Fi,
-- Bluetooth, media, battery, power, quick settings, calendar). screen_w is the
-- logical (virtual) screen width in CSS px, not the physical mode width.
-- ~420px at a 1920 logical width (ratio 0.21875), scaling with the interface
-- font size, with a 420px minimum and a flat 480px maximum so large logical
-- resolutions don't get overly wide panels.
function M.dropdown_width(base_font, screen_w)
  local scale = (tonumber(base_font) or 12) / 12
  local min_w = math.floor(420 * scale + 0.5)
  local max_w = math.floor(480 * scale + 0.5)
  return math.max(min_w, math.min(max_w, math.floor((tonumber(screen_w) or 0) * 0.21875 * scale)))
end

-- Keep the Waybar strip clickable while a full-screen dropdown is open: the
-- overlay's input region starts below the bar, so clicking another Waybar
-- module reaches Waybar directly and switches dropdowns in one click.
function M.exclude_top_strip(win, cairo, sw, sh, top)
  if not win or not win.input_shape_combine_region then return false end
  return pcall(function()
    local region = cairo.Region.create()
    region:union_rectangle(cairo.RectangleInt({
      x = 0, y = top, width = sw, height = math.max(0, sh - top),
    }))
    win:input_shape_combine_region(region)
  end)
end

return M
