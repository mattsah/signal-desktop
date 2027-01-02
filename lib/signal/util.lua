-- Shared Lua utilities: process execution, files, templates, formatting.
local M = {}

local S = require("signal")

function M.shell_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Keep parallel Rust compilation within available memory. Profiles choose how
-- much memory each job needs: heavy Slint/Blitz builds get fewer jobs than
-- small GTK/Rust tools. CARGO_BUILD_JOBS always overrides.
function M.cargo_jobs(profile)
  local override = os.getenv("CARGO_BUILD_JOBS")
  if override and override:match("^%d+$") and tonumber(override) > 0 then
    return override
  end
  local per_job_gb, max_jobs = 4, 4
  if type(profile) == "table" then
    per_job_gb = tonumber(profile.per_job_gb) or per_job_gb
    max_jobs = tonumber(profile.max) or max_jobs
  elseif type(profile) == "number" then
    max_jobs = profile
  end
  local meminfo = M.read("/proc/meminfo") or ""
  local avail_kb = tonumber(meminfo:match("MemAvailable:%s+(%d+)")) or 0
  if avail_kb <= 0 then return "1" end
  local avail_gb = avail_kb / (1024 * 1024)
  local jobs = math.floor(avail_gb / per_job_gb)
  return tostring(math.max(1, math.min(max_jobs, jobs)))
end

function M.trim(s)
  return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

function M.read(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return content
end

function M.write(path, content)
  local f = io.open(path, "w")
  if not f then return nil, "cannot write " .. path end
  f:write(content)
  f:close()
  return true
end

function M.exists(path)
  return path ~= nil and io.open(path, "r") ~= nil
end

function M.is_link(path)
  local p = io.popen("test -L " .. M.shell_quote(path) .. " && echo yes")
  if not p then return false end
  local out = p:read("*a")
  p:close()
  return out:match("yes") ~= nil
end

function M.readlink(path)
  local p = io.popen("readlink " .. M.shell_quote(path))
  if not p then return nil end
  local out = p:read("*l")
  p:close()
  return out
end

local mkdir_cache = {}

local function is_directory(path)
  -- Appending "/." succeeds only for directories, without spawning mkdir/test.
  local f = io.open(path .. "/.", "r")
  if f then f:close(); return true end
  return false
end

function M.mkdir(path)
  if mkdir_cache[path] then return end
  if is_directory(path) then
    mkdir_cache[path] = true
    return
  end
  os.execute("mkdir -p " .. M.shell_quote(path))
  mkdir_cache[path] = true
end

function M.rm(path)
  mkdir_cache[path] = nil
  os.execute("rm -rf " .. M.shell_quote(path))
end

local which_cache = {}

function M.which(cmd)
  if which_cache[cmd] ~= nil then return which_cache[cmd] or nil end
  local p = io.popen("command -v " .. M.shell_quote(cmd) .. " 2>/dev/null")
  if not p then return nil end
  local out = p:read("*l")
  p:close()
  local result = out and out ~= "" and out or nil
  which_cache[cmd] = result or false
  return result
end

function M.pkg_installed(pkg)
  -- Multi-arch packages can have both amd64 and i386 entries; dpkg-query then
  -- prints multiple records, so check each line rather than matching the whole
  -- output as one string.
  local p = io.popen("dpkg-query -W -f='${Status}\\n' " .. M.shell_quote(pkg) .. " 2>/dev/null")
  if not p then return false end
  local out = p:read("*a") or ""
  p:close()
  for line in out:gmatch("[^\r\n]+") do
    if line == "install ok installed" then return true end
  end
  return false
end

function M.pkg_version(pkg)
  local p = io.popen("dpkg-query -W -f='${Version}\\n' " .. M.shell_quote(pkg) .. " 2>/dev/null")
  if not p then return nil end
  local out = p:read("*l")
  p:close()
  return out and out ~= "" and out or nil
end

function M.file_size(path)
  local f = io.open(path, "rb")
  if not f then return 0 end
  local size = f:seek("end")
  f:close()
  return size or 0
end

function M.format_bytes(n)
  if n < 1024 then return n .. " B" end
  if n < 1024 * 1024 then return string.format("%.0f kB", n / 1024) end
  return string.format("%.1f MB", n / (1024 * 1024))
end

local run_seq = 0
local proc_id = (function()
  local f = io.open("/proc/self/stat", "r")
  if f then
    local pid = (f:read("*l") or ""):match("^(%d+)")
    f:close()
    if pid then return pid end
  end
  return tostring(os.time()) .. "-" .. tostring(math.random(100000))
end)()

-- Run a command synchronously, capturing stdout+stderr. Never prints to the terminal.
function M.run(cmd, opts)
  opts = opts or {}
  local capture = opts.log == "/dev/null"
  local log = opts.log or (S.LOGS .. "/signal-" .. os.date("%Y%m%d-%H%M%S") .. ".log")
  run_seq = run_seq + 1
  local tag = proc_id .. "-" .. run_seq
  if capture then
    -- Fast captured path: no temp files or log-directory mkdir; append an
    -- exit-status marker to the merged output instead of a separate status file.
    local p = io.popen("(" .. cmd .. ") 2>&1; printf '\\n__SIGNAL_RC__%d\\n' $?", "r")
    if not p then return false, 1, "", log end
    local out = p:read("*a") or ""
    p:close()
    local body, rc = out:match("^(.*)\n__SIGNAL_RC__(%d+)\n*$")
    if body == nil then return false, 1, out, log end
    local code = tonumber(rc) or 1
    return code == 0, code, body, log
  end
  M.mkdir(S.LOGS)
  local status = log .. ".status"
  os.remove(status)
  local redir = opts.append and ">>" or ">"
  local full = "(" .. cmd .. ") " .. redir .. " " .. M.shell_quote(log) .. " 2>&1; echo $? > " .. M.shell_quote(status)
  os.execute(full)
  local code = tonumber(M.read(status) or "1") or 1
  local output = M.read(log) or ""
  os.remove(status)
  return code == 0, code, output, log
end

-- Launch a long-running command asynchronously; caller polls M.spawn_done().
function M.spawn(cmd, log, status)
  M.mkdir(S.LOGS)
  os.remove(status)
  -- Detached subshell: captures all output into log, writes exit code when done.
  os.execute("( ( " .. cmd .. " ) > " .. M.shell_quote(log) .. " 2>&1; echo $? > " .. M.shell_quote(status) .. " ) </dev/null >/dev/null 2>&1 &")
  return true
end

function M.spawn_done(status)
  local raw = M.read(status)
  if not raw then return false, nil end
  return true, tonumber(raw:match("%d+")) or 1
end

-- Launch a command fully detached from the caller's process group/scope so
-- Waybar module cleanup or an exiting dropdown cannot kill it.
function M.spawn_detached(cmd)
  local prefix = M.which("systemd-run") and
    "setsid systemd-run --user --scope --quiet --collect -- " or "setsid "
  os.execute(prefix .. cmd .. " >/dev/null 2>&1 < /dev/null &")
end

-- Extract the last meaningful error line from a captured command log.
function M.log_error_line(log_text, code, fallback, opts)
  opts = opts or {}
  local skip = opts.skip or {
    "^Warning:", "^Attempting ", "^Changing ", "^Device ", "^%[",
  }
  local lines = {}
  for line in (tostring(log_text or "") .. "\n"):gmatch("(.-)\n") do
    line = M.trim(M.strip_ansi(line))
    if line ~= "" then lines[#lines + 1] = line end
  end
  for i = #lines, 1, -1 do
    local l = lines[i]:gsub("^Error:%s*", ""):gsub("^Failed%s*", "")
    local ignored = l == ""
    if not ignored then
      for _, pat in ipairs(skip) do
        if l:match(pat) then ignored = true; break end
      end
    end
    if not ignored then return M.truncate(l, opts.max_len or 60) end
  end
  return (fallback or "Command failed") .. " (exit " .. tostring(code or 1) .. ")"
end


function M.tail(path, maxlines)
  local text = M.read(path)
  if not text or text == "" then return {} end
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    lines[#lines + 1] = line
  end
  local start = math.max(1, #lines - (maxlines or 20) + 1)
  local out = {}
  for i = start, #lines do out[#out + 1] = lines[i] end
  return out
end

function M.render(template, vars)
  return (template:gsub("{{([a-z_][a-z0-9_]*)}}", function(key)
    local v = vars[key]
    assert(v ~= nil, "unresolved template placeholder: " .. key)
    return tostring(v)
  end))
end

function M.ensure_link(target, source, dry_run, log)
  if dry_run then
    log(target .. " -> " .. source .. " (would link)")
    return true
  end
  M.mkdir(target:match("^(.*)/[^/]+$"))
  if M.is_link(target) then
    if M.readlink(target) == source then return true end
    local backup = S.CONFIG_HOME .. "/signal-de-backups/" .. os.date("%Y%m%d-%H%M%S")
    M.mkdir(backup)
    os.execute("mv " .. M.shell_quote(target) .. " " .. M.shell_quote(backup))
    log("backed up old symlink " .. target .. " -> " .. backup)
  elseif M.exists(target) then
    local backup = S.CONFIG_HOME .. "/signal-de-backups/" .. os.date("%Y%m%d-%H%M%S")
    M.mkdir(backup)
    os.execute("mv " .. M.shell_quote(target) .. " " .. M.shell_quote(backup))
    log("backed up existing " .. target .. " -> " .. backup)
  end
  local ok = os.execute("ln -s " .. M.shell_quote(source) .. " " .. M.shell_quote(target))
  log("linked " .. target .. " -> " .. source)
  return ok == true or ok == 0
end

function M.strip_ansi(s)
  return (tostring(s):gsub("\27%[[0-9;?]*[ -/]*[@-~]", ""))
end

local function char_count(s)
  if utf8 and utf8.codes then
    local ok, n = pcall(function()
      local c = 0
      for _ in utf8.codes(s) do c = c + 1 end
      return c
    end)
    if ok then return n end
  end
  local n = 0
  for i = 1, #s do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then n = n + 1 end
  end
  return n
end

local function char_prefix(s, count)
  if utf8 and utf8.offset then
    local ok, pos = pcall(utf8.offset, s, count + 1)
    if ok then return s:sub(1, (pos or (#s + 1)) - 1) end
  end
  local n, i = 0, 1
  while i <= #s and n < count do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then n = n + 1 end
    i = i + 1
  end
  return s:sub(1, i - 1)
end

function M.truncate(s, max)
  s = M.strip_ansi(s):gsub("[\r\n]", " ")
  if char_count(s) <= max then return s end
  if max <= 1 then return max == 1 and "…" or "" end
  return char_prefix(s, max - 1) .. "…"
end

function M.pad(s, width, right)
  s = M.truncate(s, width)
  local pad = string.rep(" ", math.max(0, width - char_count(s)))
  return right and (pad .. s) or (s .. pad)
end

return M
