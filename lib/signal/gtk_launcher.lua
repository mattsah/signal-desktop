-- Re-exec a GTK3/layer-shell command under Lua 5.3 + lua-lgi.
-- The bin/ entry points start with lua5.4 (always available from bootstrap),
-- then hand off to the system Lua 5.3 + lua-lgi or the bundled fallback.
local M = {}

local function quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function exists(path)
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

local function find_lua53()
  if exists("/usr/bin/lua5.3") then return "/usr/bin/lua5.3" end
  if exists("/usr/local/bin/lua5.3") then return "/usr/local/bin/lua5.3" end
  local p = io.popen("command -v lua5.3 2>/dev/null")
  if not p then return nil end
  local path = p:read("*l")
  p:close()
  return path
end

local function system_lgi()
  return exists("/usr/lib/x86_64-linux-gnu/lua/5.3/lgi/corelgilua51.so") or
         exists("/usr/lib/x86_64-linux-gnu/lua/5.3/lgi/core.so") or
         exists("/usr/lib/lua/5.3/lgi/corelgilua51.so") or
         exists("/usr/lib/lua/5.3/lgi/core.so")
end

-- opts: root, cmd (bin/signal-de-* name), cli (module under lib/cli/),
--       label (human label for errors), log (log filename in ~/.cache/signal-de/logs).
function M.run(opts)
  local root = opts.root
  local args = opts.args or arg or {}

  if _VERSION == "Lua 5.3" then
    package.path = root .. "/lib/?.lua;" .. root .. "/lib/?/init.lua;" .. package.path
    require("cli." .. opts.cli).main(args)
    return
  end

  local home = os.getenv("HOME") or ""
  local bundle = home .. "/.local/share/signal-de/lua53"
  local sys_lua53 = find_lua53()
  local bin, env = nil, ""
  if sys_lua53 and system_lgi() then
    bin = sys_lua53
  elseif exists(bundle .. "/usr/bin/lua5.3") then
    bin = bundle .. "/usr/bin/lua5.3"
    env = "LD_LIBRARY_PATH=" .. quote(bundle .. "/usr/lib/x86_64-linux-gnu") ..
          " LUA_PATH=" .. quote(root .. "/lib/?.lua;" .. root .. "/lib/?/init.lua;" ..
            bundle .. "/usr/share/lua/5.3/?.lua;" .. bundle .. "/usr/share/lua/5.3/?/init.lua;;") ..
          " LUA_CPATH=" .. quote(bundle .. "/usr/lib/x86_64-linux-gnu/lua/5.3/?.so;;") .. " "
  else
    local msg = opts.label .. " needs Lua 5.3 + lua-lgi — run ./signal install"
    io.stderr:write(opts.cmd .. ": " .. msg .. "\n")
    os.execute("notify-send " .. quote(opts.notify_app or "Signal") .. " " ..
      quote(msg) .. " >/dev/null 2>&1 &")
    os.exit(1)
  end

  local gi_dir = home .. "/.local/share/signal-de/girepository-1.0"
  if exists(gi_dir .. "/GtkLayerShell-0.1.typelib") then
    env = env .. "GI_TYPELIB_PATH=" .. quote(gi_dir) .. " "
  end

  local log_dir = home .. "/.cache/signal-de/logs"
  if not exists(log_dir) then os.execute("mkdir -p " .. quote(log_dir)) end
  local log = log_dir .. "/" .. opts.log
  local function logline(s)
    local f = io.open(log, "a")
    if f then f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. s .. "\n"); f:close() end
  end
  logline("launch: " .. table.concat(args, " "))
  local cmd = env .. "exec " .. quote(bin) .. " " .. quote(root .. "/bin/" .. opts.cmd)
  for i = 1, #args do cmd = cmd .. " " .. quote(args[i]) end
  cmd = cmd .. " 2>> " .. quote(log)
  local ok, how, code = os.execute(cmd)
  logline("exit: ok=" .. tostring(ok) .. " how=" .. tostring(how) .. " code=" .. tostring(code))
  if ok then os.exit(0) end
  if how == "signal" then os.exit(128 + (code or 0)) end
  os.exit(code or 1)
end

return M
