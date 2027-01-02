-- Detect graphical apps that are still running without an open window so the
-- background tray bridge can expose them as clickable StatusNotifierItems.
local S = require("signal")
local U = require("signal.util")

local M = {}

-- Launchers/interpreters that should not be treated as the app executable.
local SKIP_BINS = {
  sh = true, bash = true, dash = true, zsh = true, fish = true,
  env = true, flatpak = true, snap = true, gapplication = true,
  ["systemd-run"] = true, setsid = true, ["dbus-launch"] = true,
  ["gtk-launch"] = true, ["xdg-open"] = true,
  python = true, python3 = true, perl = true, node = true, ruby = true,
  gjs = true, java = true, wine = true, ["gamemoderun"] = true,
  mangohud = true,
}

local function split_exec(str)
  local out, cur, quote = {}, {}, nil
  local i, n = 1, #tostring(str or "")
  while i <= n do
    local c = str:sub(i, i)
    if quote then
      if c == quote then
        quote = nil
      elseif c == "\\" and quote == '"' and i < n then
        i = i + 1
        cur[#cur + 1] = str:sub(i, i)
      else
        cur[#cur + 1] = c
      end
    else
      if c == '"' or c == "'" then
        quote = c
      elseif c:match("%s") then
        if #cur > 0 then
          out[#out + 1] = table.concat(cur)
          cur = {}
        end
      elseif c == "\\" and i < n then
        i = i + 1
        cur[#cur + 1] = str:sub(i, i)
      else
        cur[#cur + 1] = c
      end
    end
    i = i + 1
  end
  if #cur > 0 then out[#out + 1] = table.concat(cur) end
  return out
end

local function base_name(token)
  return tostring(token or ""):match("([^/]+)$") or tostring(token or "")
end

-- Executable basename a desktop entry launches (skipping env/flatpak/style
-- wrappers). Terminal entries are excluded separately.
function M.exec_program(exec)
  local tokens = split_exec(exec)
  local i = 1
  while tokens[i] do
    local t = tokens[i]
    local base = base_name(t)
    if base == "env" then
      i = i + 1
      while tokens[i] and tokens[i]:match("^[%w_]+=") do i = i + 1 end
    elseif base == "gapplication" or base == "flatpak" or base == "snap" then
      return nil
    elseif SKIP_BINS[base] then
      return nil
    elseif t:match("%%.") then
      i = i + 1
    else
      return base
    end
  end
  return nil
end

local function entry_eligible(e)
  if type(e) ~= "table" or not e.id or not e.name or e.name == "" then return false end
  if e.id:match("^signal%-") then return false end
  if e.terminal == true then return false end
  if e.categories and e.categories.TerminalEmulator then return false end
  return M.exec_program(e.exec) ~= nil
end

-- Map executable basename -> desktop entry. When several role-specific
-- entries share one binary (Flectar Mail/Calendar/Contacts), prefer the main
-- (shortest) desktop id.
function M.desktop_index(entries)
  local by_bin = {}
  for _, e in ipairs(entries or {}) do
    if entry_eligible(e) then
      local bin = M.exec_program(e.exec)
      local cur = by_bin[bin]
      if not cur or #e.id < #cur.id or (#e.id == #cur.id and e.id < cur.id) then
        by_bin[bin] = e
      end
    end
  end
  return by_bin
end

function M.parse_processes(text)
  local list = {}
  for line in tostring(text or ""):gmatch("[^\n]+") do
    local pid, ppid, stat, args = line:match("^%s*(%d+)%s+(%d+)%s+(%S+)%s+(.*)$")
    if pid and not tostring(stat):match("^Z") then
      args = U.trim(args)
      local argv0 = args:match('^"[^"]+"') or args:match("^%S+") or ""
      argv0 = argv0:gsub('^"', ""):gsub('"$', "")
      local exe = base_name(argv0)
      if exe ~= "" and not args:find("<defunct>", 1, true) then
        list[#list + 1] = {
          pid = tonumber(pid), ppid = tonumber(ppid),
          stat = stat, args = args, exe = exe,
        }
      end
    end
  end
  return list
end

-- PIDs belonging to open windows (plus ancestors/descendants) and the
-- normalized app ids of open windows.
function M.window_tree(processes, windows)
  local parent, children = {}, {}
  for _, p in ipairs(processes or {}) do
    parent[p.pid] = p.ppid
    if p.ppid and p.ppid > 0 then
      local list = children[p.ppid]
      if not list then list = {}; children[p.ppid] = list end
      list[#list + 1] = p.pid
    end
  end
  local marked = {}
  local function mark(id)
    local stack = { id }
    while #stack > 0 do
      local cur = table.remove(stack)
      if cur and not marked[cur] then
        marked[cur] = true
        for _, child in ipairs(children[cur] or {}) do
          if not marked[child] then stack[#stack + 1] = child end
        end
      end
    end
  end
  local open_keys = {}
  for _, w in ipairs(windows or {}) do
    local pid = tonumber(w.pid)
    if pid and pid > 0 then
      mark(pid)
      local cur = parent[pid]
      while cur and cur > 0 and not marked[cur] do
        marked[cur] = true
        cur = parent[cur]
      end
    end
    local app = tostring(w.app_id or ""):lower():gsub("%.desktop$", "")
    if app ~= "" then open_keys[app] = true end
  end
  return marked, open_keys
end

local function app_keys(app)
  local keys, seen = {}, {}
  local function add(value)
    value = U.trim(tostring(value or "")):lower()
    if value == "" then return end
    value = value:gsub("%.desktop$", "")
    if value == "" or seen[value] then return end
    seen[value] = true
    keys[#keys + 1] = value
  end
  add(app.id)
  add(app.name)
  local icon = tostring(app.icon or "")
  if icon:sub(1, 1) ~= "/" then add(icon) end
  add(M.exec_program(app.exec or ""))
  return keys
end

local function app_record(e, pids)
  return {
    id = e.id,
    name = e.name,
    icon = e.icon or "",
    exec = e.exec or "",
    path = e.path or "",
    categories = e.categories or {},
    generic = e.generic or "",
    comment = e.comment or "",
    keywords = e.keywords or "",
    pids = pids,
  }
end

local function sort_apps(list)
  table.sort(list, function(a, b)
    local an, bn = a.name:lower(), b.name:lower()
    if an ~= bn then return an < bn end
    return a.id < b.id
  end)
  return list
end

-- Return both currently windowed apps and windowless apps in one scan so the
-- tray bridge can track which process instances have actually had a window.
function M.scan_apps(entries, processes, windows)
  local by_bin = M.desktop_index(entries)
  local marked, open_keys = M.window_tree(processes, windows)
  local matched, order = {}, {}
  for _, p in ipairs(processes or {}) do
    local e = by_bin[p.exe]
    if e then
      local rec = matched[e.id]
      if not rec then
        rec = { entry = e, pids = {} }
        matched[e.id] = rec
        order[#order + 1] = e.id
      end
      rec.pids[#rec.pids + 1] = p.pid
    end
  end
  local background, windowed = {}, {}
  for _, id in ipairs(order) do
    local rec = matched[id]
    local e = rec.entry
    local has_window = false
    for _, key in ipairs(app_keys(e)) do
      if open_keys[key] then has_window = true; break end
    end
    if not has_window then
      for _, pid in ipairs(rec.pids) do
        if marked[pid] then has_window = true; break end
      end
    end
    local app = app_record(e, rec.pids)
    if has_window then
      windowed[#windowed + 1] = app
    else
      background[#background + 1] = app
    end
  end
  return {
    background = sort_apps(background),
    windowed = sort_apps(windowed),
  }
end

function M.background_apps(entries, processes, windows)
  return M.scan_apps(entries, processes, windows).background
end

-- Existing tray apps (e.g. Telegram) already expose StatusNotifierItems;
-- avoid adding a duplicate background icon for them.
function M.filter_existing_sni(apps, sni_ids, sni_pids)
  local existing = {}
  for _, id in ipairs(sni_ids or {}) do
    local value = U.trim(tostring(id or "")):lower():gsub("%.desktop$", "")
    if value ~= "" then existing[value] = true end
  end
  local existing_pids = {}
  for _, pid in ipairs(sni_pids or {}) do
    pid = tonumber(pid)
    if pid and pid > 0 then existing_pids[pid] = true end
  end
  if next(existing) == nil and next(existing_pids) == nil then return apps end
  local out = {}
  for _, app in ipairs(apps or {}) do
    local duplicate = false
    for _, pid in ipairs(app.pids or {}) do
      if existing_pids[tonumber(pid) or -1] then
        duplicate = true
        break
      end
    end
    for _, key in ipairs(app_keys(app)) do
      if duplicate then break end
      if existing[key] then
        duplicate = true
        break
      end
      for other in pairs(existing) do
        if #other >= 4 and
           (other:sub(1, #key + 1) == key .. "." or
            key:sub(1, #other + 1) == other .. ".") then
          duplicate = true
          break
        end
      end
      if duplicate then break end
    end
    if not duplicate then out[#out + 1] = app end
  end
  return out
end

function M.uid()
  local uid = (U.read("/proc/self/status") or ""):match("Uid:%s*(%d+)")
  if uid then return uid end
  local _, _, out = U.run("id -u 2>/dev/null", { log = "/dev/null" })
  return (U.trim(out or ""):match("^%d+")) or tostring(os.getenv("UID") or "")
end

function M.list_processes(uid)
  local ok, _, out = U.run("LC_ALL=C ps -u " .. U.shell_quote(uid or M.uid()) ..
    " -ww -o pid=,ppid=,stat=,args= 2>/dev/null", { log = "/dev/null" })
  return M.parse_processes(ok and out or "")
end

-- Collect an app's matching PIDs plus all descendant processes so quitting it
-- from the tray does not leave helper/child processes behind.
function M.descendant_pids(pids, processes)
  local roots, children = {}, {}
  for _, pid in ipairs(pids or {}) do
    pid = tonumber(pid)
    if pid and pid > 0 then roots[pid] = true end
  end
  for _, p in ipairs(processes or {}) do
    local pid, ppid = tonumber(p.pid), tonumber(p.ppid)
    if pid and pid > 0 and ppid and ppid > 0 then
      local list = children[ppid]
      if not list then list = {}; children[ppid] = list end
      list[#list + 1] = pid
    end
  end
  local out, seen, stack = {}, {}, {}
  for pid in pairs(roots) do stack[#stack + 1] = pid end
  while #stack > 0 do
    local pid = table.remove(stack)
    if not seen[pid] then
      seen[pid] = true
      out[#out + 1] = pid
      for _, child in ipairs(children[pid] or {}) do
        if not seen[child] then stack[#stack + 1] = child end
      end
    end
  end
  table.sort(out)
  return out
end

function M.terminate_command(pids, signal)
  local list = {}
  for _, pid in ipairs(pids or {}) do
    pid = tonumber(pid)
    if pid and pid > 0 then list[#list + 1] = tostring(pid) end
  end
  if #list == 0 then return nil end
  local flag = tostring(signal or "TERM"):upper() == "KILL" and "-KILL" or "-TERM"
  return "kill " .. flag .. " " .. table.concat(list, " ")
end

-- Stable process start token from /proc/<pid>/stat (field 22) so a delayed
-- SIGKILL never hits a recycled PID.
function M.process_start(pid)
  pid = tonumber(pid)
  if not pid or pid <= 0 then return nil end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return nil end
  local rest = stat:match("^%d+ %(.*%) (.*)$")
  if not rest then return nil end
  local fields = {}
  for value in rest:gmatch("%S+") do fields[#fields + 1] = value end
  return fields[20]
end

-- Identity for one process instance, stable across window open/close but
-- different for a relaunch (even if the PID is reused).
function M.process_key(pid)
  local start = M.process_start(pid)
  if not start then return nil end
  return tostring(pid) .. ":" .. tostring(start)
end

function M.mark_windowed(seen, pids, keys)
  seen = seen or {}
  local changed = false
  for _, pid in ipairs(pids or {}) do
    local key = keys and keys[tonumber(pid)] or M.process_key(pid)
    if key and not seen[key] then
      seen[key] = true
      changed = true
    end
  end
  return changed
end

-- Only expose windowless apps whose current process instance has previously
-- had an open window. Freshly launched apps stay hidden until their first
-- window exists, then appear once that window is closed while still running.
function M.filter_closed_windows(apps, seen, keys)
  seen = seen or {}
  local out = {}
  for _, app in ipairs(apps or {}) do
    for _, pid in ipairs(app.pids or {}) do
      local key = keys and keys[tonumber(pid)] or M.process_key(pid)
      if key and seen[key] then
        out[#out + 1] = app
        break
      end
    end
  end
  return out
end

function M.list(opts)
  opts = opts or {}
  local entries = opts.entries
  if not entries then
    entries = require("signal.apps").visible_entries()
  end
  local processes = opts.processes
  if not processes then
    processes = M.list_processes(opts.uid)
  end
  local windows = opts.windows
  if windows == nil then
    local Win = require("signal.windows")
    Win.invalidate()
    windows = Win.list()
  end
  local scan = M.scan_apps(entries, processes, windows)
  if opts.with_windowed then return scan end
  return scan.background
end

return M
