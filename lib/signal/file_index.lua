-- Persistent visible-home file index for the launcher. Queries read the last
-- complete cache (or the in-progress partial while the first index is being
-- built) without scanning synchronously; refreshes run in a detached worker.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.CACHE = S.CACHE .. "/file-index.v2"
M.PARTIAL = M.CACHE .. ".part"
M.STAMP = M.CACHE .. ".stamp"
M.PID = S.CACHE .. "/file-index.pid"
M.MAX_AGE = 300
M.MAX_ENTRIES = 200000

local NOISE_SEGMENTS = {
  node_modules = true,
  ["__pycache__"] = true,
  target = true,
}

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function pid_alive(pid)
  if not pid or pid <= 0 then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  return state ~= nil and state ~= "Z"
end

function M.is_noisy_path(path, require_home)
  if not path or path == "" or path == S.HOME then return true end
  local home_prefix = S.HOME .. "/"
  if require_home and path:sub(1, #home_prefix) ~= home_prefix then return true end
  local rel = path
  if rel:sub(1, #home_prefix) == home_prefix then
    rel = rel:sub(#home_prefix + 1)
  end
  for seg in rel:gmatch("[^/]+") do
    if seg:sub(1, 1) == "." then return true end
    if NOISE_SEGMENTS[seg] then return true end
  end
  return false
end

function M.fd_binary()
  local env_bin = os.getenv("SIGNAL_FD_BIN")
  if env_bin ~= nil then
    if env_bin ~= "" and U.exists(env_bin) then return env_bin end
    return nil
  end
  local bin = U.which("fd") or U.which("fdfind")
  if bin then return bin end
  local cargo_bin = S.HOME .. "/.cargo/bin/fd"
  if U.exists(cargo_bin) then return cargo_bin end
  return nil
end

local function fd_command()
  local fd = M.fd_binary()
  if not fd then return nil end
  return table.concat({
    U.shell_quote(fd), "--type", "f", "--type", "d",
    "--color", "never", "--print0",
    "--no-ignore", "--exclude", ".git", "--exclude", "node_modules",
    "--exclude", "__pycache__", "--exclude", "target",
    ".", U.shell_quote(S.HOME), "2>/dev/null",
  }, " ")
end

local function find_command()
  return "find " .. U.shell_quote(S.HOME) .. " -mindepth 1" ..
    " \\( -name " .. U.shell_quote(".*") ..
    " -o -name node_modules -o -name __pycache__ -o -name target \\) -prune" ..
    " -o \\( -type f -o -type d \\) -print0 2>/dev/null"
end

local function stream_paths(cmd, on_path)
  local p = io.popen(cmd, "r")
  if not p then return false, 0 end
  local pending = ""
  local seen, accepted = {}, 0
  local capped = false
  while not capped do
    local chunk = p:read(65536)
    if not chunk then break end
    local data = pending .. chunk
    local pos = 1
    while true do
      local z = data:find("\0", pos, true)
      if not z then break end
      local path = data:sub(pos, z - 1):gsub("/+$", "")
      pos = z + 1
      if path ~= "" and not path:find("[\r\n]") and not seen[path] and
         not M.is_noisy_path(path, true) then
        seen[path] = true
        accepted = accepted + 1
        on_path(path, accepted)
        if accepted >= M.MAX_ENTRIES then
          capped = true
          break
        end
      end
    end
    pending = data:sub(pos)
  end
  local ok, how, code = p:close()
  if ok or how == "exit" and code == 0 then return true, accepted end
  return capped, accepted
end

function M.worker_running()
  local pid = tonumber((U.read(M.PID) or ""):match("^%s*(%d+)"))
  if not pid then return false end
  if pid_alive(pid) then return true end
  os.remove(M.PID)
  return false
end

local function acquire_lock()
  if M.worker_running() then return false end
  U.mkdir(S.CACHE)
  U.write(M.PID, tostring(own_pid()) .. "\n")
  return true
end

local function release_lock()
  local pid = tonumber((U.read(M.PID) or ""):match("^%s*(%d+)"))
  if pid and pid == own_pid() then os.remove(M.PID) end
end

local function remove_partial()
  if U.exists(M.PARTIAL) then os.remove(M.PARTIAL) end
end

function M.refresh()
  if not acquire_lock() then return false, "already running" end
  U.mkdir(S.CACHE)
  local writer, werr = io.open(M.PARTIAL, "wb")
  if not writer then
    release_lock()
    return false, werr or ("cannot write " .. M.PARTIAL)
  end
  local pending_flush = 0
  local function write_path(path, count)
    writer:write(path, "\n")
    pending_flush = pending_flush + 1
    if pending_flush >= 256 then
      writer:flush()
      pending_flush = 0
    end
    if count % 512 == 0 then writer:flush() end
  end

  local ok, accepted = false, 0
  local fdcmd = fd_command()
  if fdcmd then
    ok, accepted = stream_paths(fdcmd, write_path)
  end
  if not ok then
    writer:close()
    writer = assert(io.open(M.PARTIAL, "wb"))
    pending_flush = 0
    ok, accepted = stream_paths(find_command(), write_path)
  end
  writer:flush()
  writer:close()

  if not ok then
    remove_partial()
    release_lock()
    return false, "file scan failed"
  end

  local renamed, rename_err = os.rename(M.PARTIAL, M.CACHE)
  if not renamed then
    remove_partial()
    release_lock()
    return false, rename_err or "could not update file index"
  end
  for _, suffix in ipairs({ "", ".part", ".stamp" }) do
    local old = S.CACHE .. "/file-index.v1" .. suffix
    if U.exists(old) then os.remove(old) end
  end

  local stamp_tmp = M.STAMP .. ".tmp." .. tostring(own_pid())
  local stamp = "v2\n" .. tostring(os.time()) .. "\n" .. tostring(accepted) .. "\n"
  if U.write(stamp_tmp, stamp) then
    os.rename(stamp_tmp, M.STAMP)
  else
    os.remove(stamp_tmp)
  end
  release_lock()
  return true, accepted
end

function M.stamp_info()
  local text = U.read(M.STAMP)
  if not text then return nil, math.huge end
  local epoch = tonumber(text:match("^v2\n(%d+)"))
  local count = tonumber(text:match("^v2\n%d+\n(%d+)"))
  if not epoch then return nil, math.huge end
  return count or 0, math.max(0, os.time() - epoch)
end

function M.stamp_age()
  local _, age = M.stamp_info()
  return age
end

function M.ensure_async(opts)
  opts = opts or {}
  local max_age = opts.max_age or M.MAX_AGE
  if not opts.force and M.stamp_age() <= max_age then return false end
  if M.worker_running() then return false end
  U.mkdir(S.CACHE)
  local bin = os.getenv("SIGNAL_FILE_INDEX_BIN")
  if not bin or bin == "" then
    bin = S.ROOT .. "/bin/signal-de-file-index"
  end
  local cmd = U.shell_quote(bin) .. " --refresh"
  U.spawn_detached(cmd)
  return true
end

function M.source()
  if U.exists(M.CACHE) then return M.CACHE end
  if U.exists(M.PARTIAL) then return M.PARTIAL end
  return nil
end

-- Query the persistent cache in C (grep) so large home trees never require
-- loading every path into Lua tables on each launcher open/keystroke.
function M.search(query, limit)
  local tokens = {}
  for tok in tostring(query or ""):gmatch("%S+") do
    tokens[#tokens + 1] = tok:lower()
  end
  if #tokens == 0 then return {} end
  local source = M.source()
  if not source then return {} end
  local grep = U.which("grep") or "/usr/bin/grep"
  local quoted_grep = U.shell_quote(grep)
  local quoted_source = U.shell_quote(source)
  local stages = {}
  for i, tok in ipairs(tokens) do
    local stage = "LC_ALL=C " .. quoted_grep .. " -Fi -- " .. U.shell_quote(tok)
    if i == 1 then stage = stage .. " " .. quoted_source end
    stages[#stages + 1] = stage .. " 2>/dev/null"
  end
  local cmd = table.concat(stages, " | ") ..
    " | head -n " .. tostring(limit or 400)
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok then return {} end
  local paths, seen = {}, {}
  for line in tostring(out or ""):gmatch("[^\n]+") do
    if not seen[line] and not M.is_noisy_path(line, true) then
      seen[line] = true
      paths[#paths + 1] = line
    end
  end
  return paths
end

return M
