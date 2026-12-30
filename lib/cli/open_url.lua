-- `signal-de-open-url`: open a link in the default browser and optionally focus
-- that browser window through Niri (Wayland launch activation + explicit focus).
local S = require("signal")
local U = require("signal.util")
local T = require("signal.theme")
local Json = require("signal.json")

local M = {}

local ALLOWED_SCHEMES = { http = true, https = true, mailto = true, tel = true }

function M.is_allowed_url(url)
  url = tostring(url or ""):match("^%s*(.-)%s*$")
  local scheme = url:match("^([%w%+%-%.]+):")
  if not scheme then return false end
  scheme = scheme:lower()
  if not ALLOWED_SCHEMES[scheme] then return false end
  return #url > #scheme + 1
end

local function niri_bin()
  local local_bin = S.LOCAL_BIN .. "/niri-sde"
  if U.exists(local_bin) then return local_bin end
  return U.which("niri-sde")
end

local function niri_live()
  return (os.getenv("NIRI_SOCKET") or "") ~= ""
end

local function niri(args)
  local bin = niri_bin()
  if not bin then return false end
  return U.run(U.shell_quote(bin) .. " msg " .. args, { log = "/dev/null" })
end

local function read_windows()
  local ok, _, out = niri("--json windows 2>/dev/null")
  if not ok or not out or out == "" then return {} end
  local okd, data = pcall(Json.decode, out)
  if okd and type(data) == "table" then return data end
  return {}
end

local function mono_seconds()
  local up = U.read("/proc/uptime") or ""
  local sec = up:match("^(%d+%.%d+)")
  return sec and tonumber(sec) or 0
end

local COMMON_BROWSER_IDS = {
  "firefox-esr", "firefox", "librewolf", "waterfox", "zen", "floorp",
  "chromium", "chromium-browser", "google-chrome", "google-chrome-stable",
  "brave-browser", "brave", "vivaldi-stable", "vivaldi", "opera",
  "microsoft-edge", "microsoft-edge-stable", "epiphany", "org.gnome.epiphany",
}

function M.browser_app_ids()
  local ids = {}
  local function add(value)
    value = tostring(value or ""):lower():gsub("%.desktop$", "")
    if value ~= "" then ids[value] = true end
  end
  for _, id in ipairs(COMMON_BROWSER_IDS) do add(id) end
  local ok, Apps = pcall(require, "signal.apps")
  if ok and Apps and Apps.candidates then
    local okc, list = pcall(Apps.candidates, "browser")
    if okc and type(list) == "table" then
      for _, e in ipairs(list) do
        if type(e) == "table" then
          add(e.id)
          local exec = tostring(e.exec or ""):match("^%s*\"?([^\"%s]+)")
          if exec then
            local base = exec:match("([^/]+)$")
            add(base)
          end
        end
      end
    end
  end
  return ids
end

local function is_browser_window(window, ids)
  local app = tostring(window and window.app_id or ""):lower()
  if app == "" then return false end
  if ids[app] then return true end
  for id in pairs(ids) do
    if app:find(id, 1, true) then return true end
  end
  return false
end

-- Pick the browser window to raise. Prefer a newly created window or one whose
-- title changed since before the URL launch, otherwise the existing browser.
function M.pick_browser_window(windows, before, ids)
  local best, best_score = nil, -1
  for _, window in ipairs(windows or {}) do
    if type(window) == "table" and is_browser_window(window, ids) then
      local id = window.id
      local previous = before and before[id]
      local score = 1
      local title = tostring(window.title or "")
      if previous == nil then
        score = 4
      elseif previous ~= title then
        score = 3
      end
      if score > best_score then best, best_score = window, score end
    end
  end
  return best, best_score
end

local function opener_argv()
  local xdg = U.which("xdg-open")
  if xdg then return { xdg } end
  local gio = U.which("gio")
  if gio then return { gio, "open" } end
  return nil
end

local function spawn_url(url, argv)
  if niri_live() then
    local bin = niri_bin()
    if bin then
      local parts = { U.shell_quote(bin), "msg", "action", "spawn", "--" }
      for _, arg in ipairs(argv) do parts[#parts + 1] = U.shell_quote(arg) end
      parts[#parts + 1] = U.shell_quote(url)
      local ok = U.run(table.concat(parts, " "), { log = "/dev/null" })
      if ok then return true end
    end
  end
  local parts = {}
  for _, arg in ipairs(argv) do parts[#parts + 1] = U.shell_quote(arg) end
  parts[#parts + 1] = U.shell_quote(url)
  U.spawn_detached(table.concat(parts, " "))
  return true
end

local function focus_browser(before, ids)
  if not niri_live() or not niri_bin() then return false end
  local started = mono_seconds()
  local focused = false
  while mono_seconds() - started < 1.8 do
    local window, score = M.pick_browser_window(read_windows(), before, ids)
    local elapsed = mono_seconds() - started
    if window and (score >= 3 or elapsed >= 0.25) then
      if niri("action focus-window --id " .. tostring(window.id) .. " 2>/dev/null") then
        focused = true
      end
      break
    end
    os.execute("sleep 0.08")
  end
  return focused
end

function M.main(args)
  args = args or {}
  local url = nil
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-open-url <url>")
      print("  Opens a link in the default browser and focuses the browser window")
      print("  when Settings -> Windows -> Opened links is enabled.")
      return
    elseif a ~= "--" and not url then
      url = a
    end
  end
  if not url or not M.is_allowed_url(url) then
    io.stderr:write("signal-de-open-url: expected an http, https, mailto or tel URL\n")
    os.exit(2)
  end
  local argv = opener_argv()
  if not argv then
    io.stderr:write("signal-de-open-url: no xdg-open or gio launcher found\n")
    os.exit(1)
  end
  local raw = T.load_raw()
  local is_web = url:lower():match("^https?://") ~= nil
  local focus = is_web and (raw.focus_browser_on_open ~= "off")
  local ids = focus and M.browser_app_ids() or nil
  local before = {}
  if focus and niri_live() then
    for _, window in ipairs(read_windows()) do
      if type(window) == "table" and window.id ~= nil then
        before[window.id] = tostring(window.title or "")
      end
    end
  end
  if not spawn_url(url, argv) then
    io.stderr:write("signal-de-open-url: could not launch browser\n")
    os.exit(1)
  end
  if focus then focus_browser(before, ids) end
end

return M
