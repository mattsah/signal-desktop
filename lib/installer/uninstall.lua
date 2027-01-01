-- Signal Desktop — clean terminal uninstaller (no curses/TUI).
local S = require("signal")
local U = require("signal.util")
local Sudo = require("signal.sudo")
local T = require("installer.term")

io.stdout:setvbuf("line")
io.stderr:setvbuf("line")

local M = {}

local function lua_path()
  return S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;"
end

local function options_from_args(args)
  local opts = { dry_run = false, yes = false, purge = false,
                 keep_packages = false, help = false }
  for _, a in ipairs(args or {}) do
    if a == "--dry-run" then opts.dry_run = true
    elseif a == "--yes" or a == "-y" then opts.yes = true
    elseif a == "--purge" then opts.purge = true
    elseif a == "--keep-packages" then opts.keep_packages = true
    elseif a == "--no-color" then opts.no_color = true
    elseif a == "--help" or a == "-h" then opts.help = true
    else
      return nil, "unknown option '" .. tostring(a) .. "'"
    end
  end
  return opts
end

local function usage()
  print("Usage: ./signal remove [options]   (or ./signal purge)")
  print("")
  print("  remove           Remove Signal components, packages, and caches, keeping")
  print("                   user settings and configs")
  print("  purge            Same as remove, and also remove user settings and configs")
  print("")
  print("Options:")
  print("  --dry-run        Show the plan and step through without making changes")
  print("  --yes, -y        Assume yes for prompts")
  print("  --keep-packages  Leave the signal-de Debian metapackage and dependencies")
  print("  --no-color       Disable colored output")
  print("  --help           Show this help")
  print("")
  print("User wallpapers, accounts, and machine/user-installed packages are kept.")
end

local function ensure_sudo()
  if Sudo.available() then
    local passfile = os.getenv("SIGNAL_SUDO_PASSWORD_FILE")
    if Sudo.verify(passfile) then return Sudo.env_prefix(passfile) end
    T.error("Sudo authentication failed.")
    return nil
  end
  if os.execute("sudo -n true 2>/dev/null") == true then
    os.execute("(while sudo -n true 2>/dev/null; do sleep 30; done) >/dev/null 2>&1 &")
    return ""
  end
  T.warn("Sudo access is needed to remove system files and packages.")
  local user = os.getenv("USER")
  if not user or user == "" then
    local _, _, out = U.run("id -un 2>/dev/null", { log = "/dev/null" })
    user = U.trim(out or "")
    if user == "" then user = "user" end
  end
  if not T.stdin_tty then
    if os.execute("sudo -v") ~= true then
      T.error("Sudo authentication failed.")
      return nil
    end
    return ""
  end
  for _ = 1, 3 do
    local password = T.password("Sudo password for " .. user .. ": ")
    if not password or password == "" then
      T.error("Sudo authentication cancelled.")
      return nil
    end
    local passfile, err = Sudo.write_password(password)
    if not passfile then T.error(tostring(err)); return nil end
    if Sudo.verify(passfile) then return Sudo.env_prefix(passfile) end
    Sudo.cleanup()
    T.error("Incorrect password. Try again.")
  end
  T.error("Sudo authentication failed.")
  return nil
end

local function main(args)
  local opts, err = options_from_args(args)
  if not opts then
    io.stderr:write("uninstall: " .. err .. "\n")
    return 2
  end
  if opts.help then usage(); return 0 end
  local dry = opts.dry_run
  local assume_yes = opts.yes or os.getenv("SIGNAL_YES") == "1"
  local function lua_cmd(code)
    return "LUA_PATH=" .. U.shell_quote(lua_path()) ..
      " lua5.4 -e " .. U.shell_quote(code)
  end
  local restore_access = true
  local function flags()
    return string.format("dry_run=%s,purge=%s,keep_packages=%s,restore_access=%s",
      tostring(dry), tostring(opts.purge), tostring(opts.keep_packages),
      tostring(restore_access))
  end
  local step_defs = {
    {
      title = "Remove session integration",
      detail = "restore login manager, remove links and browser/shell hooks",
      code = function()
        return string.format([[local U=require("signal.uninstall")
local ok,err=U.remove_session(print,{%s})
if not ok then io.stderr:write(tostring(err).."\n"); os.exit(1) end
print("session integration removed")]], flags())
      end,
    },
    {
      title = "Remove components",
      detail = "source builds, recommended apps and marked configs",
      code = function()
        return string.format([[local U=require("signal.uninstall")
local ok,err=U.remove_components(print,{%s})
if not ok then io.stderr:write(tostring(err).."\n"); os.exit(1) end
print("installed components removed")]], flags())
      end,
    },
    {
      title = "Remove configs and assets",
      detail = "managed configs, themes, fonts, icons and bundled wallpaper",
      code = function()
        return string.format([[local U=require("signal.uninstall")
local ok,err=U.remove_configs(print,{%s})
if not ok then io.stderr:write(tostring(err).."\n"); os.exit(1) end
print("configs and assets cleaned")]], flags())
      end,
    },
    {
      title = "Clear caches",
      detail = "dependency sources, build caches, palettes and logs",
      code = function()
        return string.format([[local U=require("signal.uninstall")
local ok,err=U.remove_caches(print,{%s})
if not ok then io.stderr:write(tostring(err).."\n"); os.exit(1) end
print("caches cleared")]], flags())
      end,
    },
    {
      title = "Remove packages",
      detail = "remove signal-de metapackage and auto-installed dependencies",
      code = function()
        return string.format([[local U=require("signal.uninstall")
local ok,err=U.remove_packages(print,{%s})
if not ok then io.stderr:write(tostring(err).."\n"); os.exit(1) end
print("Debian packages cleaned")]], flags())
      end,
    },
  }

  local step_titles = {}
  for _, step in ipairs(step_defs) do step_titles[#step_titles + 1] = step.title end
  T.set_step_titles(step_titles)
  T.header("Signal Desktop", "Debian stable · uninstall")
  T.println("  " .. T.bold("Uninstall plan"))
  T.println("")
  for i, step in ipairs(step_defs) do
    T.plan_step(i, step.title, step.detail, #step_defs)
  end
  T.println("")
  local mode = dry and "Dry run — no changes will be made"
    or (opts.purge and "Uninstall — remove Signal configs/caches"
      or "Uninstall — keep user configs and wallpapers")
  T.println("  " .. T.dim(T.pad("Mode", 8)) .. mode)
  if opts.keep_packages then
    T.println("  " .. T.dim(T.pad("Packages", 8)) .. "kept (--keep-packages)")
  end
  T.println("  " .. T.dim(T.pad("Logs", 8)) .. S.LOGS .. "/step-*.log")
  T.println("")
  T.note("User wallpapers, accounts, and user-installed packages are preserved.")
  T.println("")
  local proceed = T.confirm(dry and "Start the dry run?" or "Proceed with uninstall?", true)
  if not proceed then
    T.println("  Cancelled.")
    return 0
  end
  if not dry then
    local access = require("signal.login_access").detect()
    local has_access = false
    for _, u in ipairs(access.users) do
      if u.acl_has_x or u.in_group or (u.mode and u.mode ~= "700") then
        has_access = true; break
      end
    end
    if has_access then
      T.println("")
      T.note("Signal granted the login greeter access to your home(s).")
      restore_access = T.confirm(
        "Remove the login greeter's access and restore home permissions? (recommended: yes)", true)
    end
  end
  local sudo_prefix = ""
  if not dry then
    sudo_prefix = ensure_sudo()
    if not sudo_prefix then return 1 end
  end
  for i = 1, #step_defs do
    os.remove(S.LOGS .. string.format("/step-%02d.log", i))
    os.remove(S.LOGS .. string.format("/step-%02d.status", i))
  end
  U.mkdir(S.LOGS)
  local started = os.time()
  for i, step in ipairs(step_defs) do
    local log_file = S.LOGS .. string.format("/step-%02d.log", i)
    local status_file = S.LOGS .. string.format("/step-%02d.status", i)
    local cmd = sudo_prefix .. lua_cmd(step.code())
    U.spawn(cmd, log_file, status_file)
    local code = nil
    while true do
      local done, rc = U.spawn_done(status_file)
      if done then code = rc; break end
      os.execute("sleep 0.08")
    end
    os.remove(status_file)
    local elapsed = math.max(0, os.time() - started)
    if code == 0 then
      local lines = U.tail(log_file, 20)
      local summary = "done"
      for j = #lines, 1, -1 do
        local s = U.strip_ansi(lines[j] or ""):match("^%s*(.-)%s*$")
        if s ~= "" then summary = U.truncate(s, 76); break end
      end
      T.command_done(i, #step_defs, step.title, summary, elapsed)
    else
      T.command_failed(i, #step_defs, step.title, code,
        U.tail(log_file, 8), log_file)
      if not assume_yes then
        T.note("Stopped at step " .. i .. " · logs: " .. S.LOGS)
      end
      Sudo.cleanup()
      return code or 1
    end
  end
  if not dry and U.exists(S.CACHE) then
    -- Keep nothing behind once all steps succeeded, including uninstall logs.
    U.rm(S.CACHE)
  end
  T.println("")
  T.success(dry and "Dry run complete — no changes were made."
    or "Signal Desktop has been uninstalled.")
  local elapsed = math.max(0, os.time() - started)
  T.println("  " .. T.dim(string.format("%d steps completed in %s",
    #step_defs, T.format_duration(elapsed))))
  T.println("")
  T.println("  " .. T.bold("Next steps"))
  if dry then
    T.bullet("No changes were made.")
  else
    T.bullet("Log out or reboot to leave the Signal session.")
    if not opts.purge then
      T.bullet("User configs/settings were preserved; use ./signal purge to remove them.")
    end
    if opts.keep_packages then
      T.bullet("The signal-de metapackage and its packages were kept.")
    end
  end
  T.println("")
  Sudo.cleanup()
  return 0
end

function M.main(args)
  local ok, code = xpcall(function() return main(args) end, debug.traceback)
  Sudo.cleanup()
  if not ok then
    io.stderr:write(tostring(code) .. "\n")
    os.exit(1)
  end
  os.exit(code or 0)
end

return M
