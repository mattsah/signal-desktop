-- Safe behavioral/path tests: isolated HOME/XDG, stub installers/binaries, and
-- dry-run paths. Never triggers a real update, logout, lock, suspend, or apt.
local H = require("harness")
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local tests = {}

local function temp_home()
  local base = os.getenv("TMPDIR") or "/tmp"
  local p = io.popen("mktemp -d " .. U.shell_quote(base ..
    "/signal-de-behavior-test-XXXXXX") .. " 2>/dev/null")
  local path = p and p:read("*l") or nil
  if p then p:close() end
  assert(path and path ~= "", "could not create temporary home")
  U.mkdir(path .. "/.config")
  U.mkdir(path .. "/.local/share")
  U.mkdir(path .. "/.cache")
  U.mkdir(path .. "/.runtime")
  return path
end

local function cleanup(path)
  if path and path ~= "" then
    U.run("rm -rf " .. U.shell_quote(path), { log = "/dev/null" })
  end
end

-- Wallpaper tests need only a file with a supported image extension: the
-- library validates by extension and hashes bytes (sha1sum), never by decoding.
-- Generate tiny unique placeholders in the isolated HOME so no committed binary
-- fixtures are required.
local function fixture_image(tmp, name)
  local p = tmp .. "/" .. name
  assert(U.write(p, "signal-de fixture image " .. name .. "\n"))
  return p
end

local function lua_path()
  return S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;"
end

local function env_prefix(home, extra)
  local pieces = {
    "env", "-u", "NIRI_SOCKET", "-u", "XDG_SESSION_ID",
    "-u", "SUDO_ASKPASS", "-u", "SIGNAL_SUDO_PASSWORD_FILE",
    U.shell_quote("HOME=" .. home),
    U.shell_quote("XDG_CONFIG_HOME=" .. home .. "/.config"),
    U.shell_quote("XDG_DATA_HOME=" .. home .. "/.local/share"),
    U.shell_quote("XDG_CACHE_HOME=" .. home .. "/.cache"),
    U.shell_quote("XDG_RUNTIME_DIR=" .. home .. "/.runtime"),
  }
  for _, kv in ipairs(extra or {}) do
    pieces[#pieces + 1] = U.shell_quote(kv)
  end
  return table.concat(pieces, " ")
end

local function run_isolated(home, command, extra, timeout_sec)
  local cmd = env_prefix(home, extra) .. " timeout " ..
    tostring(timeout_sec or 20) .. " " .. command .. " 2>&1"
  return U.run(cmd, { log = "/dev/null" })
end

local function write_stub(path, body)
  local parent = path:match("^(.*)/[^/]+$")
  if parent then U.mkdir(parent) end
  assert(U.write(path, "#!/usr/bin/env lua5.4\n" .. body))
  U.run("chmod +x " .. U.shell_quote(path), { log = "/dev/null" })
end

local function stub_body(label)
  return table.concat({
    "local out = os.getenv('SIGNAL_TEST_STUB_OUT')",
    "if out and out ~= '' then",
    "  local f = assert(io.open(out, 'a'))",
    "  f:write(" .. string.format("%q", label) ..
      " .. ' ' .. table.concat(arg, ' ') .. ' update=' .. tostring(os.getenv('SIGNAL_UPDATE')) .. ' yes=' .. tostring(os.getenv('SIGNAL_YES')) .. '\\n')",
    "  f:close()",
    "end",
    "os.exit(0)",
    "",
  }, "\n")
end

local function git(args, cwd)
  local cmd = "git" .. (cwd and (" -C " .. U.shell_quote(cwd)) or "") ..
    " " .. args
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok then error("git setup failed: " .. cmd .. "\n" .. tostring(out), 0) end
  return out
end

local function commit_file(repo, name, content, message)
  assert(U.write(repo .. "/" .. name, content))
  git("add -A", repo)
  git("commit -q -m " .. U.shell_quote(message), repo)
end

local function init_repo(repo)
  U.mkdir(repo)
  git("init -q -b main", repo)
  git("config user.name SignalTest", repo)
  git("config user.email signal@example.invalid", repo)
  git("config commit.gpgsign false", repo)
end

local function setup_repo_with_remote(tmp, behind)
  local remote = tmp .. "/remote.git"
  local work = tmp .. "/repo"
  local upstream = tmp .. "/upstream"
  git("init -q --bare " .. U.shell_quote(remote))
  init_repo(work)
  commit_file(work, "README.md", "initial\n", "initial")
  git("remote add origin " .. U.shell_quote(remote), work)
  git("push -q -u origin main", work)
  git("symbolic-ref HEAD refs/heads/main", remote)
  if behind then
    git("clone -q " .. U.shell_quote(remote) .. " " .. U.shell_quote(upstream))
    git("config user.name SignalTest", upstream)
    git("config user.email signal@example.invalid", upstream)
    git("config commit.gpgsign false", upstream)
    commit_file(upstream, "updated.txt", "updated\n", "updated")
    git("push -q origin main", upstream)
  end
  return remote, work
end

local function update_apply(home, repo, install_cmd, marker, timeout_sec)
  local code = [[
    local Update = require("signal.update")
    local function log(line)
      io.stdout:write(tostring(line), "\n")
      io.stdout:flush()
    end
    local ok, message, needs_logout = Update.apply(log, {
      root = os.getenv("SIGNAL_TEST_REPO"),
      install_cmd = os.getenv("SIGNAL_TEST_INSTALL"),
      notify = false,
    })
    print("RESULT", tostring(ok), tostring(message), tostring(needs_logout))
    os.exit(ok and 0 or 1)
  ]]
  return run_isolated(home, "timeout " .. tostring(timeout_sec or 20) ..
    " lua5.4 -e " .. U.shell_quote(code), {
      "LUA_PATH=" .. lua_path(),
      "SIGNAL_TEST_REPO=" .. repo,
      "SIGNAL_TEST_INSTALL=" .. install_cmd,
      "SIGNAL_TEST_STUB_OUT=" .. marker,
    }, timeout_sec or 20)
end

tests["update apply local-only fallback uses stub installer without real update"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local remote = tmp .. "/empty.git"
    local repo = tmp .. "/repo"
    git("init -q --bare " .. U.shell_quote(remote))
    init_repo(repo)
    commit_file(repo, "README.md", "initial\n", "initial")
    git("remote add origin " .. U.shell_quote(remote), repo)
    local marker = tmp .. "/stub.out"
    local stub = tmp .. "/stub-install"
    write_stub(stub, stub_body("install"))

    local ok, _, out = update_apply(tmp, repo, stub, marker)
    if not ok then error("update fallback failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\ttrue", "update apply succeeded")
    H.contains(out, "Reinstalled from local source", "local-only message")
    H.contains(out, "No tracked branch on remote", "empty remote fallback")
    local recorded = U.read(marker)
    H.ok(recorded ~= nil, "stub installer must run")
    H.contains(recorded, "update --yes", "installer args")
    H.contains(recorded, "update=1", "update mode env")
    H.contains(recorded, "yes=1", "assume yes env")
    local state = Json.decode(assert(U.read(tmp .. "/.cache/signal-de/update-state.json")))
    H.eq(state.phase, "done", "final phase")
    H.eq(state.local_only, true, "local-only state")
    H.eq(state.last_result, true, "success recorded")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["update apply pulls a clean remote change and invokes stub installer"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local _, repo = setup_repo_with_remote(tmp, true)
    local marker = tmp .. "/stub.out"
    local stub = tmp .. "/stub-install"
    write_stub(stub, stub_body("install"))

    local ok, _, out = update_apply(tmp, repo, stub, marker)
    if not ok then error("remote update path failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\ttrue", "update apply succeeded")
    H.contains(out, "Latest changes pulled", "pull path ran")
    H.ok(U.exists(repo .. "/updated.txt"), "remote change was pulled")
    H.ok(U.exists(marker), "stub installer ran")
    local state = Json.decode(assert(U.read(tmp .. "/.cache/signal-de/update-state.json")))
    H.eq(state.phase, "done", "final phase")
    H.eq(state.local_only, false, "remote update state")
    H.eq(state.behind, 0, "behind cleared")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["installer update pulls upstream only when needed and refuses dirty pulls"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local _, repo = setup_repo_with_remote(tmp, true)
    local code = [[
      local Update = require("signal.update")
      local root = os.getenv("SIGNAL_TEST_REPO")
      local ok, status, msg = Update.update_working_copy(root, function(line)
        io.stdout:write("LOG ", tostring(line), "\n")
      end)
      print("PULL", tostring(ok), tostring(status), tostring(msg))
      os.exit(ok and 0 or 1)
    ]]
    local function run(repo_path)
      return run_isolated(tmp, "timeout 20 lua5.4 -e " ..
        U.shell_quote(code), {
          "LUA_PATH=" .. lua_path(),
          "SIGNAL_TEST_REPO=" .. repo_path,
        }, 20)
    end
    local ok1, _, out1 = run(repo)
    if not ok1 then error("update pull failed:\n" .. tostring(out1), 0) end
    H.contains(out1, "PULL\ttrue\tpulled", "behind working copy pulled")
    H.contains(out1, "Pulling 1 upstream change", "pull logged")
    H.ok(U.exists(repo .. "/updated.txt"), "upstream commit applied")
    local ok2, _, out2 = run(repo)
    if not ok2 then error("second update pull failed:\n" .. tostring(out2), 0) end
    H.contains(out2, "PULL\ttrue\tcurrent", "up-to-date working copy not pulled")

    U.mkdir(tmp .. "/dirty")
    local _, dirty_repo = setup_repo_with_remote(tmp .. "/dirty", true)
    assert(U.write(dirty_repo .. "/dirty.txt", "local edit\n"))
    local ok3, _, out3 = run(dirty_repo)
    H.ok(not ok3, "dirty behind checkout refuses pull")
    H.contains(out3, "Local changes present", "dirty guard message")
    H.ok(not U.exists(dirty_repo .. "/updated.txt"), "dirty checkout not modified")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["update apply refuses dirty checkout before invoking installer"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local _, repo = setup_repo_with_remote(tmp, true)
    assert(U.write(repo .. "/dirty.txt", "local edit\n"))
    local marker = tmp .. "/stub.out"
    local stub = tmp .. "/stub-install"
    write_stub(stub, stub_body("install"))

    local ok, _, out = update_apply(tmp, repo, stub, marker)
    H.ok(not ok, "dirty update should fail")
    H.contains(out, "Local changes present", "dirty guard message")
    H.ok(not U.exists(marker), "stub installer must not run")
    local state = Json.decode(assert(U.read(tmp .. "/.cache/signal-de/update-state.json")))
    H.eq(state.phase, "error", "error phase")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["lock, suspend and idle dry-run paths do not launch session actions"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local gtklock = tmp .. "/gtklock-stub"
    local swayidle = tmp .. "/swayidle-stub"
    write_stub(gtklock, stub_body("gtklock"))
    write_stub(swayidle, "os.exit(0)\n")
    local extra = {
      "SIGNAL_GTKLOCK_BIN=" .. gtklock,
      "SIGNAL_SWAYIDLE_BIN=" .. swayidle,
      "SIGNAL_TEST_STUB_OUT=" .. marker,
    }

    local ok_lock, _, out_lock = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-lock") .. " --dry-run --no-fade",
      extra, 20)
    if not ok_lock then error("lock dry-run failed:\n" .. tostring(out_lock), 0) end
    H.contains(out_lock, "--layout", "lock layout args")
    H.contains(out_lock, "--style", "lock style args")
    H.contains(out_lock, "--time-format", "lock time format")
    H.contains(out_lock, "--date-format", "lock date format")
    H.ok(not U.exists(marker), "gtklock must not launch in dry-run")
    H.ok(not U.exists(tmp .. "/.cache/signal-de/logs/lock.log"),
      "dry-run must not write lock log")

    local ok_suspend, _, out_suspend = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-suspend") .. " --dry-run --no-fade",
      extra, 20)
    if not ok_suspend then
      error("suspend dry-run failed:\n" .. tostring(out_suspend), 0)
    end
    H.contains(out_suspend, "lock before suspend:", "suspend lock path")
    H.contains(out_suspend, "suspend: systemctl --no-block suspend", "suspend command")
    H.ok(not U.exists(marker), "suspend dry-run must not launch lock")
    H.ok(not U.exists(tmp .. "/.cache/signal-de/logs/suspend.log"),
      "dry-run must not write suspend log")

    local ok_idle, _, out_idle = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-idle") .. " --print", extra, 20)
    if not ok_idle then error("idle print failed:\n" .. tostring(out_idle), 0) end
    H.contains(out_idle, swayidle, "resolved swayidle binary")
    H.contains(out_idle, "-w", "swayidle wait flag")
    H.contains(out_idle, "signal-de-lock --idle", "idle lock handler")
    H.contains(out_idle, "signal-de-suspend --idle", "idle suspend handler")
    H.contains(out_idle, "before-sleep", "before-sleep handler")
    H.contains(out_idle, "signal-de-lock --no-fade", "before-sleep lock handler")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["idle display dim and screen-off timers work independently"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local cfg_dir = tmp .. "/.config/signal-de"
    U.mkdir(cfg_dir)
    local theme = assert(U.read(S.THEME_DEFAULT))
    theme = theme:gsub("lock_timeout=300", "lock_timeout=300")
      :gsub("dim_timeout=0", "dim_timeout=120")
      :gsub("dim_brightness=30", "dim_brightness=35")
      :gsub("screen_off_timeout=0", "screen_off_timeout=600")
      :gsub("suspend_timeout=900", "suspend_timeout=900")
      :gsub("lock_fade_ms=2000", "lock_fade_ms=200")
    assert(U.write(cfg_dir .. "/theme.conf", theme))

    local swayidle = tmp .. "/swayidle-stub"
    write_stub(swayidle, "os.exit(0)\n")
    local dim_marker = tmp .. "/brightness.log"
    local brightness = tmp .. "/brightnessctl-stub"
    write_stub(brightness, table.concat({
      "local f = assert(io.open(os.getenv('SCREEN_TEST_BRIGHTNESS_LOG'), 'a'))",
      "f:write(table.concat(arg, ' ') .. '\\n')",
      "f:close()",
      "if arg[#arg] == 'get' then io.stdout:write('500\\n') end",
      "os.exit(0)",
    }, "\n") .. "\n")
    local niri_marker = tmp .. "/niri.log"
    local niri = tmp .. "/.local/bin/niri-sde"
    write_stub(niri, table.concat({
      "local f = assert(io.open(os.getenv('SCREEN_TEST_NIRI_LOG'), 'a'))",
      "f:write(table.concat(arg, ' ') .. '\\n')",
      "f:close()",
      "os.exit(0)",
    }, "\n") .. "\n")
    local extra = {
      "SIGNAL_SWAYIDLE_BIN=" .. swayidle,
      "SIGNAL_BRIGHTNESSCTL_BIN=" .. brightness,
      "SCREEN_TEST_BRIGHTNESS_LOG=" .. dim_marker,
      "SCREEN_TEST_NIRI_LOG=" .. niri_marker,
      "NIRI_SOCKET=test-socket",
    }

    local ok_idle, _, out_idle = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-idle") .. " --print",
      extra, 20)
    if not ok_idle then error("idle print failed:\n" .. tostring(out_idle), 0) end
    H.contains(out_idle, "signal-de-screen --dim",
      "dim timeout is scheduled")
    H.contains(out_idle, "signal-de-screen --off",
      "screen-off timeout is scheduled")
    H.contains(out_idle, "signal-de-screen --restore",
      "display timeouts restore on activity")
    local i_dim = out_idle:find("'timeout' '120'", 1, true)
    local i_lock = out_idle:find("'timeout' '300'", 1, true)
    local i_off = out_idle:find("'timeout' '600'", 1, true)
    H.ok(i_dim and i_lock and i_off and i_dim < i_lock and i_lock < i_off,
      "idle timeouts are sorted ascending")

    local screen_bin = U.shell_quote(S.ROOT .. "/bin/signal-de-screen")
    local ok_dim, _, out_dim = run_isolated(tmp,
      screen_bin .. " --dim", extra, 15)
    if not ok_dim then error("screen dim failed:\n" .. tostring(out_dim), 0) end
    local dim_log = U.read(dim_marker) or ""
    H.contains(dim_log, "-q -m -c backlight get", "reads current brightness")
    H.contains(dim_log, "-q -c backlight set 35%", "applies configured dim level")
    local dim_state = tmp .. "/.cache/signal-de/screen-dim.state"
    H.contains(assert(U.read(dim_state)), "500", "saves original brightness")
    os.remove(dim_marker)
    local ok_restore, _, out_restore = run_isolated(tmp,
      screen_bin .. " --restore", extra, 15)
    if not ok_restore then
      error("screen restore failed:\n" .. tostring(out_restore), 0)
    end
    H.contains(assert(U.read(dim_marker)), "-q -c backlight set 500",
      "restores original brightness on activity")
    H.ok(not U.exists(dim_state), "dim state cleared after restore")

    local pending = tmp .. "/.cache/signal-de/screen-off.pending"
    local active = tmp .. "/.cache/signal-de/screen-off.active"
    assert(U.write(pending, "tok1\n"))
    local ok_off, _, out_off = run_isolated(tmp,
      screen_bin .. " --off-worker tok1", extra, 15)
    if not ok_off then error("screen off worker failed:\n" .. tostring(out_off), 0) end
    local niri_log = U.read(niri_marker) or ""
    H.contains(niri_log, "signal-fade-to-black --duration-ms 200",
      "screen-off fades using fade setting")
    H.contains(niri_log, "power-off-monitors", "screen-off powers off monitors")
    H.contains(niri_log, "signal-clear-fade", "screen-off clears held fade")
    H.ok(U.exists(active), "active screen-off state recorded")
    os.remove(niri_marker)
    local ok_restore_off = run_isolated(tmp, screen_bin .. " --restore", extra, 15)
    H.ok(ok_restore_off, "screen-off restore succeeds")
    H.contains(assert(U.read(niri_marker)), "power-on-monitors",
      "activity powers monitors back on")
    H.ok(not U.exists(active), "active screen-off state cleared")

    os.remove(niri_marker)
    assert(U.write(pending, "tok2\n"))
    local bg = env_prefix(tmp, extra) .. " " .. screen_bin ..
      " --off-worker tok2 >/dev/null 2>&1 < /dev/null &"
    U.run(bg, { log = "/dev/null" })
    os.execute("sleep 0.06")
    local ok_cancel = run_isolated(tmp, screen_bin .. " --restore", extra, 15)
    H.ok(ok_cancel, "activity during fade restores screen")
    os.execute("sleep 0.35")
    local cancel_log = U.read(niri_marker) or ""
    H.ok(not cancel_log:find("power-off-monitors", 1, true),
      "canceled screen-off must not power off monitors")
    H.contains(cancel_log, "signal-clear-fade",
      "activity during fade clears the fade overlay")
    H.ok(not U.exists(active), "canceled screen-off leaves no active state")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["launcher file search reads a persistent cache refreshed in the background"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    U.mkdir(tmp .. "/Signal")
    U.mkdir(tmp .. "/Signal/Projects")
    U.mkdir(tmp .. "/.cache/signal-de")
    U.mkdir(tmp .. "/node_modules")
    assert(U.write(tmp .. "/Signal/README.md", "# Signal README\n"))
    assert(U.write(tmp .. "/.cache/signal-de/README.md", "hidden noise\n"))
    assert(U.write(tmp .. "/node_modules/README.md", "noise\n"))
    local fixture = tmp .. "/fixture.nul"
    assert(U.write(fixture, tmp .. "/Signal/README.md\0" ..
      tmp .. "/Signal/Projects/\0" ..
      tmp .. "/.cache/signal-de/README.md\0" ..
      tmp .. "/node_modules/README.md\0"))
    local fd_log = tmp .. "/fd.log"
    local fd = tmp .. "/fd-stub"
    write_stub(fd, table.concat({
      "local log = os.getenv('SIGNAL_FD_LOG')",
      "if log and log ~= '' then",
      "  local f = assert(io.open(log, 'a'))",
      "  f:write('args ' .. table.concat(arg, ' ') .. '\\n'); f:close()",
      "end",
      "local f = assert(io.open(os.getenv('SIGNAL_FD_FIXTURE'), 'rb'))",
      "io.write(f:read('*a')); f:close()",
    }, "\n") .. "\n")
    local code = [[
      local FI = require("signal.file_index")
      local U = require("signal.util")
      local ok, count = FI.refresh()
      print("REFRESH", tostring(ok), tostring(count))
      local fd_log = U.read(os.getenv("SIGNAL_FD_LOG")) or ""
      print("FD_TYPES", tostring(fd_log:find("--type f --type d", 1, true) ~= nil))
      os.remove(os.getenv("SIGNAL_FD_LOG"))
      local O = require("cli.overview")
      local group = O.build_groups("files")[1]
      local items = group.fetch("Signal")
      local found, found_dir, hidden = false, false, false
      for _, item in ipairs(items) do
        local path = item.action and item.action.path or ""
        if path:find("/Signal/README.md", 1, true) then found = true end
        if path == os.getenv("HOME") .. "/Signal/Projects" then found_dir = true end
        if path:find("/.cache/", 1, true) or path:find("/node_modules/", 1, true) then
          hidden = true
        end
      end
      print("FOUND", tostring(found), "DIR", tostring(found_dir), "HIDDEN", tostring(hidden))
      local spawned = {}
      U.spawn_detached = function(cmd) spawned[#spawned + 1] = cmd end
      local fresh = FI.ensure_async()
      assert(U.write(FI.PID, (U.read("/proc/self/stat"):match("^(%d+)")) .. "\n"))
      local locked = FI.ensure_async({ max_age = -1 })
      os.remove(FI.PID)
      local stale = FI.ensure_async({ max_age = -1 })
      print("ASYNC", tostring(fresh), tostring(locked), tostring(stale),
        tostring(#spawned), tostring((spawned[1] or ""):find("--refresh", 1, true) ~= nil))
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "SIGNAL_FD_BIN=" .. fd,
      "SIGNAL_FD_FIXTURE=" .. fixture,
      "SIGNAL_FD_LOG=" .. fd_log,
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then
      error("launcher file search test failed:\n" .. tostring(out), 0)
    end
    H.contains(out, "REFRESH\ttrue\t2", "visible file and folder index built")
    H.contains(out, "FD_TYPES\ttrue", "fd indexes both files and directories")
    H.contains(out, "FOUND\ttrue\tDIR\ttrue\tHIDDEN\tfalse",
      "visible README.md and folder found, hidden excluded")
    H.contains(out, "ASYNC\tfalse\tfalse\ttrue\t1\ttrue",
      "background refresh skips fresh/locked caches and spawns when stale")
    H.ok(not U.exists(fd_log), "fetch reads persistent cache without scanning")
    local source = assert(U.read(S.ROOT .. "/lib/signal/file_index.lua"))
    H.contains(source, "-type f -o -type d",
      "find fallback indexes both files and directories")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["launcher file search exposes partial cache entries while indexing"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    U.mkdir(tmp .. "/Signal")
    assert(U.write(tmp .. "/Signal/Partial.md", "one\n"))
    assert(U.write(tmp .. "/Signal/Incomplete.md", "two\n"))
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local FI = require("signal.file_index")
      U.mkdir(S.CACHE)
      local fixture = S.HOME .. "/Signal/Partial.md\n" ..
        S.HOME .. "/.cache/Partial.md\n" ..
        S.HOME .. "/Signal/Incomplete"
      assert(U.write(FI.PARTIAL, fixture))
      local O = require("cli.overview")
      local group = O.build_groups("files")[1]
      local function has(query, needle)
        for _, item in ipairs(group.fetch(query)) do
          local path = item.action and item.action.path or ""
          if path == needle then return true end
        end
        return false
      end
      local first = has("Partial", S.HOME .. "/Signal/Partial.md")
      local hidden = has("Partial", S.HOME .. "/.cache/Partial.md")
      local before = has("Incomplete", S.HOME .. "/Signal/Incomplete.md")
      local f = assert(io.open(FI.PARTIAL, "ab"))
      f:write(".md\n")
      f:close()
      local after = has("Incomplete", S.HOME .. "/Signal/Incomplete.md")
      print("PARTIAL", tostring(first), tostring(hidden), tostring(before), tostring(after))
    ]]
    local env = env_prefix(tmp, { "LUA_PATH=" .. lua_path() })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then
      error("launcher partial cache test failed:\n" .. tostring(out), 0)
    end
    H.contains(out, "PARTIAL\ttrue\tfalse\tfalse\ttrue",
      "partial complete records are readable while trailing data is ignored")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["launcher debounces only file search and keeps overlay handoffs alive"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/overview/gui.lua"))
  H.contains(gui, 'local is_files = group.id == "files"',
    "only the files group is cached/deferred")
  H.contains(gui, "if is_files and use_cached_files then",
    "non-file groups always fetch immediately")
  H.contains(gui, "GLib.timeout_add(GLib.PRIORITY_DEFAULT, 150, function()",
    "file search uses a short debounce")
  H.contains(gui, "refresh_matches(true)", "non-file filters update immediately")
  H.contains(gui, "refresh_matches(false)", "files refresh after the debounce")
  local overview = assert(U.read(S.ROOT .. "/lib/cli/overview.lua"))
  H.contains(overview, 'local owned = UI.release("overview")',
    "overlay knows whether it still owns the launcher slot")
  H.contains(overview, "if owned and query_file then os.remove(query_file) end",
    "a superseded overlay keeps the newer query buffer")
  H.contains(overview, "if owned then close_overview() end",
    "a superseded overlay does not close the compositor overview")
  local patch = assert(U.read(S.ROOT ..
    "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "+        should_spawn = (stale || !had_file)",
    "Niri does not spawn duplicate launchers while the query file exists")
end

tests["launcher scopes use focused placeholders and hide single-section headers"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local code = [[
      local O = require("cli.overview")
      local ok_groups, windows = pcall(O.build_groups, "windows")
      if not ok_groups then print("GROUP_ERROR", windows); os.exit(1) end
      local ids = {}
      for _, group in ipairs(windows) do ids[#ids + 1] = group.id end
      print("WINDOWS", #windows, table.concat(ids, ","), windows[1] and windows[1].title or "")
      local ok_all, all = pcall(O.build_groups, "all")
      if not ok_all then print("ALL_ERROR", all); os.exit(1) end
      print("ALL_COUNT", #all)
      print("PLACEHOLDERS", O.placeholder("windows"), O.placeholder("files"),
        O.placeholder("actions"), O.placeholder("apps"), O.placeholder())
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { "LUA_PATH=" .. lua_path() }, 25)
    if not ok then
      error("launcher scope test failed:\n" .. tostring(out), 0)
    end
    H.contains(out, "WINDOWS\t1\twindows\tWindows",
      "window search contains only the windows section")
    H.contains(out, "ALL_COUNT\t6", "full launcher keeps all search sections")
    H.contains(out, "PLACEHOLDERS\tSearch windows…\tSearch files…\tSearch actions…\tSearch apps…\tSearch apps, windows, files…",
      "each launcher scope describes only what it searches")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end

  local gui = assert(U.read(S.ROOT .. "/lib/overview/gui.lua"))
  H.contains(gui, "local show_headers = #groups > 1",
    "single-section scopes omit the section heading")
  H.contains(gui, "if show_headers then", "group header rendering is conditional")
  H.contains(gui, "local placeholder_text = opts.placeholder",
    "launcher uses the scope-specific placeholder")
  local overview = assert(U.read(S.ROOT .. "/lib/cli/overview.lua"))
  H.contains(overview, "return { groups[4] }",
    "window scope leaves out window actions")
  local bindings = assert(U.read(S.ROOT .. "/config/niri/bindings.kdl"))
  H.contains(bindings,
    'Mod+Space hotkey-overlay-title="Launcher" repeat=false { spawn "signal-de-overview"; }',
    "Super+Space opens the launcher directly")
  H.not_contains(bindings, 'Mod+Space hotkey-overlay-title="Window search"',
    "Super+Space is not the window-search scope")
end

tests["notification decisions handle calendar, battery and filesystem thresholds"] = function()
  local N = require("signal.notifications")
  local now = 1760000000
  local timed = {
    start = now + 600, summary = "Standup", uid = "ev1", account_id = "a",
  }
  local all_day_start = os.time({ year = 2026, month = 4, day = 10,
    hour = 0, min = 0, sec = 0 })
  local all_day = {
    start = all_day_start, all_day = true, summary = "Trip", uid = "ev2",
    account_id = "a",
  }
  H.eq(N.calendar_trigger(timed, 900), now - 300, "timed trigger uses lead")
  local due = N.due_calendar_events({ timed, all_day }, now, 900, {})
  H.eq(#due, 1, "only the event inside its reminder window is due")
  H.eq(due[1].event.summary, "Standup", "due event identified")
  H.eq(#N.due_calendar_events({ timed }, now, 300, {}), 0,
    "event before lead window is not due")
  H.eq(#N.due_calendar_events({ timed }, now + 700, 900, {}), 0,
    "started events are not notified")
  local notified = { [N.event_key(timed)] = now }
  H.eq(#N.due_calendar_events({ timed }, now, 900, notified), 0,
    "already-notified occurrence is suppressed")
  local day_before_noon = all_day_start - 12 * 3600
  H.eq(#N.due_calendar_events({ all_day }, day_before_noon, 900, {}), 1,
    "all-day event reminds the day before at 09:00")
  H.eq(#N.due_calendar_events({ all_day }, all_day_start - 16 * 3600, 900, {}), 0,
    "all-day reminder waits until 09:00")
  local ev_msg = N.format_calendar_event(timed, { time_format = "24h",
    date_format = "month_day" })
  H.eq(ev_msg, "Standup", "event notification title")

  local notify, flag, body =
    N.battery_decision({ discharging = true, capacity = 19 }, 20, false)
  H.ok(notify and flag, "low discharging battery notifies once")
  H.contains(body, "19% remaining", "battery body has percent")
  notify, flag = N.battery_decision({ discharging = true, capacity = 18 }, 20, true)
  H.ok(not notify and flag, "low battery stays latched")
  notify, flag = N.battery_decision({ charging = true, capacity = 19 }, 20, true)
  H.ok(not notify and not flag, "charging re-arms low battery alert")
  notify, flag = N.battery_decision({ discharging = true, capacity = 25 }, 20, true)
  H.ok(not notify and not flag, "recovery above threshold plus hysteresis re-arms")
  notify, flag = N.battery_decision({ discharging = true, capacity = 21 }, 20, false)
  H.ok(not notify and not flag, "above-threshold battery is quiet")
  notify, flag, body = N.battery_full_decision(
    { charging = true, capacity = 100, plugged = true }, false)
  H.ok(notify and flag, "full charging battery notifies once")
  H.contains(body, "fully charged", "full battery body")
  notify, flag = N.battery_full_decision(
    { charging = true, capacity = 100, plugged = true }, true)
  H.ok(not notify and flag, "full battery stays latched")
  notify, flag = N.battery_full_decision(
    { discharging = true, capacity = 99, plugged = false }, true)
  H.ok(not notify and not flag, "unplugging re-arms full battery alert")

  local mem = N.parse_meminfo(table.concat({
    "MemTotal:       16000000 kB",
    "MemFree:         1000000 kB",
    "MemAvailable:    4000000 kB",
    "SwapTotal:       2000000 kB",
    "SwapFree:        1500000 kB",
  }, "\n"))
  H.eq(mem.total_kb, 16000000, "meminfo total")
  H.eq(mem.available_kb, 4000000, "meminfo uses MemAvailable")
  H.ok(math.abs(mem.used_percent - 75) < 0.01, "memory used percent")
  H.ok(math.abs(mem.swap_used_percent - 25) < 0.01, "swap used percent")
  local s_notify, s_flag, s_since =
    N.sustained_decision(92, 90, false, nil, now, 60, 5)
  H.ok(not s_notify and not s_flag and s_since == now,
    "sustained alert starts its timer")
  s_notify, s_flag = N.sustained_decision(92, 90, false, now, now + 59, 60, 5)
  H.ok(not s_notify and not s_flag, "sustained alert waits for duration")
  s_notify, s_flag = N.sustained_decision(92, 90, false, now, now + 60, 60, 5)
  H.ok(s_notify and s_flag, "sustained alert fires after duration")
  s_notify, s_flag, s_since =
    N.sustained_decision(92, 90, false, now, now + 10, 60, 5)
  H.ok(not s_notify and s_since == now, "timer persists while above threshold")
  s_notify, s_flag, s_since =
    N.sustained_decision(84, 90, true, now, now + 70, 60, 5)
  H.ok(not s_notify and not s_flag and s_since == nil,
    "hysteresis re-arms sustained alert")
  s_notify, s_flag, s_since =
    N.sustained_decision(88, 90, false, now, now + 70, 60, 5)
  H.ok(not s_notify and not s_flag and s_since == nil,
    "dropping below threshold resets pending timer")

  local fs = N.parse_filesystems(table.concat({
    "Filesystem Type 1-blocks Used Available Capacity Mounted on",
    "/dev/sda2 ext4 1000 920 80 92% /",
    "/dev/sda3 ext4 1000 500 500 50% /home",
    "tmpfs tmpfs 1000 999 1 99% /run",
    "squashfs squashfs 1000 999 1 99% /snap/app/1",
  }, "\n"))
  H.eq(#fs, 2, "pseudo/read-only mounts are ignored")
  notify, flag, body = N.filesystem_decision(fs[1], 90, false)
  H.ok(notify and flag, "full filesystem notifies")
  H.contains(body, "/ is 92% full", "filesystem body names mount and percent")
  notify, flag = N.filesystem_decision(fs[1], 90, true)
  H.ok(not notify and flag, "full filesystem stays latched")
  notify, flag = N.filesystem_decision({ mountpoint = "/", percent = 84 }, 90, true)
  H.ok(not notify and not flag, "filesystem recovery re-arms with hysteresis")
  notify, flag = N.filesystem_decision(fs[2], 90, false)
  H.ok(not notify and not flag, "space below threshold stays quiet")

  local inodes = N.parse_inodes(table.concat({
    "Filesystem Type Inodes IUsed IFree IUse% Mounted on",
    "/dev/sda2 ext4 1000 920 80 92% /",
    "/dev/sda3 ext4 1000 500 500 50% /home",
    "/dev/sda1 vfat 0 0 0 - /boot/efi",
    "tmpfs tmpfs 1000 999 1 99% /run",
  }, "\n"))
  H.eq(inodes["/"].inode_percent, 92, "inode usage parsed")
  H.eq(inodes["/boot/efi"], nil, "filesystems without inodes are skipped")
  H.eq(inodes["/run"], nil, "tmpfs inode usage ignored")
  notify, flag, body = N.inode_decision({ mountpoint = "/", inode_percent = 92,
    inodes_avail = 80 }, 90, false)
  H.ok(notify and flag, "inode exhaustion notifies")
  H.contains(body, "/ is 92% inodes used", "inode body names mount and percent")
  notify, flag = N.inode_decision({ mountpoint = "/", inode_percent = 84 }, 90, true)
  H.ok(not notify and not flag, "inode alert re-arms with hysteresis")
end

tests["auto appearance uses perceptual lightness, not WCAG luminance"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    -- A bright saturated image has low WCAG relative luminance (the old rule
    -- made it dark) but a high median HSL lightness -> auto should be light.
    local light_img = tmp .. "/light.png"
    local dark_img = tmp .. "/dark.png"
    local mid_img = tmp .. "/mid.png"
    assert(U.run("convert -size 64x36 xc:'#7fd3ff' " .. U.shell_quote(light_img)),
      "create light fixture")
    assert(U.run("convert -size 64x36 xc:'#101318' " .. U.shell_quote(dark_img)),
      "create dark fixture")
    assert(U.run("convert -size 64x36 xc:'#808080' " .. U.shell_quote(mid_img)),
      "create mid fixture")
    local code = [[
      local Auto = require("signal.autotheme")
      local function auto(path)
        local pal = assert(Auto.derive(path, "auto"))
        return pal.appearance, pal.meta.wallpaper_is_dark, pal.meta.median_l
      end
      local a1, d1, m1 = auto(os.getenv("TEST_LIGHT"))
      local a2, d2, m2 = auto(os.getenv("TEST_DARK"))
      local a3, d3, m3 = auto(os.getenv("TEST_MID"))
      print(string.format("LIGHT %s %.3f", a1, m1))
      print(string.format("DARK %s %.3f", a2, m2))
      print(string.format("MID %s %.3f", a3, m3))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 20 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "TEST_LIGHT=" .. light_img,
        "TEST_DARK=" .. dark_img,
        "TEST_MID=" .. mid_img,
      }, 25)
    if not ok then
      error("auto appearance test failed:\n" .. tostring(out), 0)
    end
    H.contains(out, "LIGHT light", "bright saturated wallpaper resolves light")
    H.contains(out, "DARK dark", "dark wallpaper resolves dark")
    H.contains(out, "MID light", "neutral grey wallpaper resolves light")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["login and lock palette follows the effective lock wallpaper"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local light_wp = tmp .. "/light.png"
    local dark_wp = tmp .. "/dark.png"
    assert(U.run("convert -size 64x36 xc:'#e8d8a0' " .. U.shell_quote(light_wp)),
      "create light desktop wallpaper")
    assert(U.run("convert -size 64x36 xc:'#101830' " .. U.shell_quote(dark_wp)),
      "create dark lock wallpaper")
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local T = require("signal.theme")
      local Features = require("signal.features")
      local LoginBg = require("signal.login_bg")
      Features.register("regreet", function() return true end)
      U.mkdir(S.USER_CONFIG)
      assert(U.write(S.THEME_CONF, U.read(S.ROOT .. "/theme/theme.conf.default")))
      T.set_many({
        wallpaper = os.getenv("TEST_LIGHT"),
        theme_mode = "auto",
        appearance = "auto",
        palette_variant = "default",
        login_use_desktop = "0",
        login_wallpaper = os.getenv("TEST_DARK"),
        login_wallpaper_mode = "fill",
        default_scale = "auto",
      })
      local t = T.load()
      local lock = LoginBg.palette(t)
      assert(t.appearance == "light", "desktop auto appearance should be light")
      assert(lock.lock_palette and lock.appearance == "dark",
        "custom dark lock wallpaper should resolve its own dark palette")
      assert(lock.bg ~= t.bg, "lock background should follow the lock wallpaper")
      T.render()
      local function read(path)
        local f = assert(io.open(path, "r"), "missing " .. path)
        local body = f:read("*a")
        f:close()
        return body
      end
      local lock_css = read(S.CONFIG_HOME .. "/gtklock/style.css")
      assert(lock_css:find(lock.bg, 1, true), "gtklock uses lock palette bg")
      assert(not lock_css:find("background-color: " .. t.bg, 1, true),
        "gtklock does not use desktop palette bg")
      local regreet_css = read(S.GREETD_DIR .. "/regreet.css")
      assert(regreet_css:find(lock.bg, 1, true), "greeter CSS uses lock palette bg")
      local regreet_toml = read(S.GREETD_DIR .. "/regreet.toml")
      assert(regreet_toml:find("application_prefer_dark_theme = true", 1, true),
        "greeter preference follows the lock palette appearance")
      local desktop_niri = read(S.CONFIG_HOME .. "/niri/theme.kdl")
      assert(desktop_niri:find(t.bg, 1, true), "desktop Niri theme keeps desktop bg")
      local firefox_before = read(S.USER_CONFIG .. "/firefox/userChrome.css")
      local niri_before = desktop_niri
      -- A lock-only change updates lock/login outputs without touching desktop
      -- theme files or Firefox chrome.
      T.set_many({ login_use_desktop = "0",
        login_wallpaper = os.getenv("TEST_LIGHT") })
      T.render_lock()
      local lock_css2 = read(S.CONFIG_HOME .. "/gtklock/style.css")
      assert(lock_css2:find(t.bg, 1, true),
        "lock-only render updates lock palette for selected lock wallpaper")
      assert(read(S.GREETD_DIR .. "/regreet.css"):find(t.bg, 1, true),
        "lock-only render updates greeter CSS")
      assert(read(S.CONFIG_HOME .. "/niri/theme.kdl") == niri_before,
        "lock-only render leaves desktop Niri theme untouched")
      assert(read(S.USER_CONFIG .. "/firefox/userChrome.css") == firefox_before,
        "lock-only render leaves Firefox chrome untouched")
      T.set_many({ login_use_desktop = "1" })
      local t2 = T.load()
      local lock2 = LoginBg.palette(t2)
      assert(lock2.bg == t2.bg and lock2.accent == t2.accent,
        "matching desktop lock wallpaper reuses the desktop palette")
      print("LOCK_PALETTE_OK")
    ]]
    local ok, _, out = run_isolated(tmp, "lua5.4 -e " .. U.shell_quote(code), {
      "LUA_PATH=" .. lua_path(),
      "TEST_LIGHT=" .. light_wp,
      "TEST_DARK=" .. dark_wp,
    }, 30)
    if not ok then error("lock palette test failed:\n" .. tostring(out), 0) end
    H.contains(out, "LOCK_PALETTE_OK", "lock/login palette follows lock wallpaper")
    local theme = assert(U.read(S.ROOT .. "/lib/signal/theme.lua"))
    H.contains(theme, "LOCK_TEMPLATES", "theme render selects lock/login templates")
    H.contains(theme, 'require("signal.login_bg").palette(t)',
      "theme render derives the lock/login palette")
    H.contains(theme, "local tmpl_m = LOCK_TEMPLATES[pair[3]] and lock_m or m",
      "lock/login templates use the lock palette mapping")
    H.contains(theme, '"login-wallpaper:"',
      "theme cache includes the lock wallpaper state")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["gtklock is source-built with a dynamic-geometry patch"] = function()
  local D = require("signal.deps")
  H.ok(D.upstream.gtklock ~= nil, "gtklock has an upstream recipe")
  H.contains(D.upstream.gtklock.url, "jovanlanik/gtklock", "gtklock upstream URL")
  local listed = false
  for _, u in ipairs(D.upstream_list()) do
    if u == D.upstream.gtklock then listed = true end
  end
  H.ok(listed, "gtklock is downloaded with the other upstream sources")
  local patch = assert(U.read(S.ROOT .. "/patches/gtklock-4.0.0-signal-geometry.patch"))
  H.contains(patch, "signal-gtklock-dynamic-geometry-v5", "patch embeds the geometry marker")
  H.contains(patch, "gint disc = geo.height / 2;",
    "gtklock uses the same logical half-height disc as the greeter")
  H.not_contains(patch, "SIGNAL_GTKLOCK_SCALE",
    "gtklock does not double-apply the fractional scale")
  H.contains(patch, "window_apply_geometry", "patch adds the runtime geometry helper")
  H.contains(patch, "set_size_request(w->input_field", "patch sizes the input field from the disc")
  H.contains(patch, "set_size_request(w->unlock_button", "patch sizes the unlock button from the disc")
  H.contains(patch, "min-width: %dpx; min-height: %dpx", "patch overrides the static disc size")
  H.contains(patch, "signal-geo-%p", "gtklock scopes each monitor's CSS to its own window")
  H.contains(patch, ".%s .glass-disc", "scoped lock CSS targets the window's own disc")
  local lock = assert(U.read(S.ROOT .. "/lib/signal/lock.lua"))
  H.contains(lock, "GTKLOCK_BIN", "lock prefers the source-built gtklock")
  -- ReGreet (greeter) gets the matching runtime geometry patch too.
  local rpatch = assert(U.read(S.ROOT .. "/patches/regreet-0.5.0-signal-geometry.patch"))
  H.contains(rpatch, "signal-regreet-dynamic-geometry-v9", "regreet geometry marker present")
  H.contains(rpatch, "skipping dynamic geometry for invalid monitor",
    "regreet skips invalid monitors instead of applying zero geometry")
  H.contains(rpatch, "skipping dynamic geometry for zero-size monitor",
    "regreet ignores transient 0x0 monitor geometry")
  H.contains(rpatch, "let keep_existing = chosen.is_none()",
    "regreet retains its previous valid monitor across transient list changes")
  H.contains(rpatch, "if geom.width() <= 0 || geom.height() <= 0",
    "regreet only selects monitors with real geometry")
  H.contains(rpatch, "display: &Display",
    "regreet enumerates monitors from the window's own display")
  H.contains(rpatch, "choose_monitor(&display, &sender)",
    "regreet selects from the window's current display")
  H.contains(rpatch, "connect_items_changed",
    "regreet re-resolves when outputs appear after startup")
  H.contains(rpatch, 'connect_notify_local(Some("geometry")',
    "regreet reacts to monitor geometry changes")
  H.contains(rpatch, 'connect_notify_local(Some("scale-factor")',
    "regreet reacts to fractional scale changes")
  H.contains(rpatch, "window.fullscreen_on_monitor(monitor);",
    "regreet re-fullscreens when its monitor changes")
  H.contains(rpatch, "apply_dynamic_geometry(monitor);",
    "regreet re-applies dynamic geometry when its monitor changes")
  H.contains(rpatch, "GEOMETRY_PROVIDER",
    "regreet reuses one dynamic geometry CSS provider")
  H.contains(rpatch, "Texture::from_file", "regreet loads the wallpaper via GDK, not glycin")
  H.contains(rpatch, "STYLE_PROVIDER_PRIORITY_APPLICATION + 2",
    "dynamic geometry outranks the user CSS")
  H.contains(rpatch, "geo.height() / 2", "regreet disc is 50% of the output height")
  H.contains(rpatch, "signal-de-greeter-apply", "regreet hooks user/monitor changes into the resolver")
  H.contains(rpatch, "apply_user_css", "regreet re-reads the selected user's CSS at startup")
  H.contains(rpatch, "apply_user_background", "regreet re-points the wallpaper at the selected user")
  H.contains(rpatch, "model.cache.get_last_user()", "regreet resolves the cached previous user at startup")
  H.contains(rpatch, "set_width_request: 460", "regreet drops the static field width for dynamic sizing")
  H.contains(rpatch, "--primary", "regreet queries the resolver for the primary connector")
  H.contains(rpatch, "connector()", "regreet matches the primary by connector name")
  -- Static field widths moved to runtime: no width-request left in the layout.
  local layout = assert(U.read(S.ROOT .. "/config/gtklock/layout.ui.tmpl"))
  H.not_contains(layout, "width-request", "lock layout has no static width request")
end

tests["reconcile keeps the core source-built components"] = function()
  local Installed = require("signal.installed")
  local desired = Installed.desired_components({})
  for _, id in ipairs({
    "niri", "alacritty", "xwayland-satellite", "gtklock",
    "session", "config", "fonts", "icon-themes", "theme-assets",
  }) do
    H.ok(desired[id] == true, "core component " .. id .. " is always desired")
  end
end

tests["greeter default bundle renders from the fixed complementary palette"] = function()
  local G = require("signal.greeter_default")
  local out = temp_home() .. "/greetd-default"
  H.ok(G.render(out, function() end), "render succeeds")
  local css = assert(U.read(out .. "/regreet.css"))
  H.contains(css, "#cf7794", "default bundle uses the complementary accent")
  H.contains(css, "#121214", "default bundle uses the complementary bg")
  local toml = assert(U.read(out .. "/regreet.toml"))
  H.contains(toml, "/usr/share/signal-de/greetd-default/wallpaper.jpg", "default wallpaper path")
  H.ok(U.exists(out .. "/wallpaper.jpg"), "wallpaper copied into the bundle")
  H.ok(U.exists(out .. "/regreet.css"), "css rendered")
end

tests["greeter resolver picks the user staging or the default bundle"] = function()
  local G = require("signal.greeter")
  H.eq(G.home_for_from("matt:x:1000:1000:M:/home/matt:/bin/bash\n", "matt"),
    "/home/matt", "home parsed from passwd")
  H.eq(G.home_for_from("matt:x:1000:1000:M:/home/matt:/bin/bash\n", "alice"),
    nil, "missing user has no home")
  H.eq(G.theme_dir_for("/nonexistent-home"), "/usr/share/signal-de/greetd-default",
    "no staging collapses to the default bundle")
  local tmp = temp_home()
  U.mkdir(tmp .. "/.signal-de-login-bg/greetd")
  assert(U.write(tmp .. "/.signal-de-login-bg/greetd/regreet.css", "x"))
  H.eq(G.staging_dir_for(tmp), tmp .. "/.signal-de-login-bg/greetd",
    "staging found when greeter files exist")
  H.eq(G.theme_dir_for(tmp), tmp .. "/.signal-de-login-bg/greetd",
    "staging wins over the default")
  cleanup(tmp)
end

tests["greeter resolver renders display blocks for stored prefs"] = function()
  local D = require("signal.display")
  local saved = D.outputs
  D.outputs = function() return { { name = "eDP-1", key = "eDP-1" } } end
  local G = require("signal.greeter")
  local blocks = G.render_display_blocks(
    '{"eDP-1":{"eDP-1":{"primary":"on","scale":"1.25"}}}', "auto")
  H.contains(blocks, "focus-at-startup", "primary resolved from stored prefs")
  H.contains(blocks, "scale 1.25", "scale resolved from stored prefs")
  H.not_contains(blocks, "position", "greeter blocks omit position")
  D.outputs = saved
end

tests["greeter apply records the resolved config without a live reload"] = function()
  local src = assert(U.read(S.ROOT .. "/lib/cli/greeter_apply.lua"))
  H.contains(src, "/var/lib/regreet", "resolver renders to a _greetd-writable dir")
  -- A runtime load-config-file knocks the fullscreened greeter out of fullscreen
  -- (border around it), so the resolver must not reload Niri live.
  H.not_contains(src, "niri-sde msg action load-config-file",
    "resolver never reloads Niri at runtime")
  -- The resolver must expose the primary connector name so ReGreet can
  -- fullscreen on the user's primary instead of the first monitor.
  H.contains(src, "--primary", "resolver supports the --primary query")
  H.contains(src, "primary_output", "resolver resolves the primary from stored prefs")
  H.contains(src, "if U.read(path) ~= content then",
    "resolver avoids rewriting unchanged greeter Niri config")
  H.contains(src, "os.rename(tmp, path)",
    "resolver writes changed greeter Niri config atomically")
end

tests["login wallpaper fit maps to the ReGreet BgFit vocabulary"] = function()
  local Bg = require("signal.login_bg")
  local saved = Bg.effective
  Bg.effective = function() return "/w", "fill", true end
  H.eq(Bg.login_fit({}), "cover", "fill -> cover")
  Bg.effective = function() return "/w", "fit", true end
  H.eq(Bg.login_fit({}), "contain", "fit -> contain")
  Bg.effective = function() return "/w", "stretch", true end
  H.eq(Bg.login_fit({}), "fill", "stretch -> fill")
  Bg.effective = saved
  H.contains(assert(U.read(S.ROOT .. "/lib/signal/lock.lua")), "--background-fit",
    "lock passes the mapped fit to gtklock")
end

tests["login disc is a CSS scrim over the raw wallpaper"] = function()
  local LoginBg = assert(U.read(S.ROOT .. "/lib/signal/login_bg.lua"))
  local regreet_css = assert(U.read(S.ROOT .. "/config/greetd/regreet.css.tmpl"))
  local lock_css = assert(U.read(S.ROOT .. "/config/gtklock/style.css.tmpl"))
  H.contains(LoginBg, "login-raw",
    "login background is the raw wallpaper (no pre-scaling)")
  H.not_contains(LoginBg, "-blur", "no baked-in blur remains")
  H.contains(regreet_css, "alpha({{bg}}, 0.75)",
    "greeter disc is a 75% appearance-matched scrim")
  H.contains(lock_css, "alpha({{bg}}, 0.75)",
    "lock disc is a 75% appearance-matched scrim")
end

tests["login and lock clock, date, and body geometry stay identical"] = function()
  local regreet_css = assert(U.read(S.ROOT .. "/config/greetd/regreet.css.tmpl"))
  local lock_css = assert(U.read(S.ROOT .. "/config/gtklock/style.css.tmpl"))
  local regreet_toml = assert(U.read(S.ROOT .. "/config/greetd/regreet.toml.tmpl"))
  local lock_ui = assert(U.read(S.ROOT .. "/config/gtklock/layout.ui.tmpl"))
  -- Clock, date, and disc geometry must match between the GTK4 greeter and the
  -- GTK3 locker, plus the space between date and form and between form rows.
  for _, needle in ipairs({ "font-size: {{login_clock_px}}px",
                            "font-size: {{login_date_px}}px",
                            "margin-top: 4px",
                            "letter-spacing: -1px",
                            "min-width: {{login_disc_px}}px",
                            "border-radius: {{login_disc_radius_px}}px" }) do
    H.contains(regreet_css, needle, "greeter CSS has " .. needle)
    H.contains(lock_css, needle, "lock CSS has " .. needle)
  end
  H.contains(regreet_css, "margin-bottom: 40px",
    "greeter clock-to-form gap is 40px")
  H.contains(regreet_toml, 'format = "{{clock_time_pattern}}"',
    "greeter clock uses shared time pattern")
  H.contains(regreet_toml, 'date_format = "{{clock_date_long}}"',
    "greeter date uses shared long date pattern")
  H.contains(lock_ui, '<property name="spacing">14</property>',
    "lock body rows use the greeter's 14px spacing")
  H.contains(lock_ui, '<property name="margin-bottom">40</property>',
    "lock clock-to-form gap matches the greeter")
  -- The unlock button sits above the caps-lock/error labels, so a failed
  -- unlock reads "below the button" like the login screen.
  local pos_status = assert(lock_ui:find('id="status-row"', 1, true))
  local pos_warn = assert(lock_ui:find('id="warning-label"', 1, true))
  local pos_err = assert(lock_ui:find('id="error-label"', 1, true))
  local pos_unlock = assert(lock_ui:find('id="unlock-button"', 1, true))
  H.ok(pos_status < pos_unlock and pos_unlock < pos_warn and pos_warn < pos_err,
    "unlock button sits above the warning/error labels")
  H.eq(select(2, lock_ui:gsub('id="status%-row"', "")), 1,
    "only one status row exists in the lock layout")
  -- The greeter runs its own Niri compositor, so it must receive the same
  -- per-output scale/mode as the session or login renders at a different
  -- logical resolution than the lock screen on scaled displays.
  local greeter_niri = assert(U.read(S.ROOT .. "/config/greetd/niri.kdl.tmpl"))
  H.contains(greeter_niri, "{{greeter_outputs_kdl}}",
    "greeter Niri config embeds session output blocks")
  local Display = require("signal.display")
  local saved_outputs = Display.outputs
  Display.outputs = function()
    return { { name = "DP-1", key = "Test Monitor 123",
               modes = { { width = 3840, height = 2160 } }, current_mode = 0 } }
  end
  local ok_blocks, blocks = pcall(Display.render_blocks,
    { display_outputs = "{}", default_scale = "auto" })
  Display.outputs = saved_outputs
  H.ok(ok_blocks, "render_blocks succeeds: " .. tostring(blocks))
  H.contains(blocks, 'output "Test Monitor 123"', "output block emitted")
  H.contains(blocks, "scale 1.25", "4K auto scale matches the session scale")
  local ok_tpl, tpl_err = pcall(function()
    local U2 = require("signal.util")
    local rendered = U2.render(greeter_niri .. "\n", {
      bg = "#000000", login_icon_data_dir = "/tmp",
      greeter_outputs_kdl = assert(blocks),
    })
    H.contains(rendered, "output ", "rendered greeter config has output block")
    H.not_contains(rendered, "{{", "no unresolved placeholders in greeter config")
  end)
  Display.outputs = saved_outputs
  H.ok(ok_tpl, "greeter niri template renders with output blocks: " ..
    tostring(tpl_err))
  -- 1080p auto-resolves to 100%, and the scale line is still emitted so Niri
  -- uses our formula instead of its own DPI-derived default (which can be 125%).
  Display.outputs = function()
    return { { name = "DP-1", key = "Small", modes = { { width = 1920, height = 1080 } },
               current_mode = 0 } }
  end
  local hd_blocks = Display.render_blocks({ display_outputs = "{}", default_scale = "auto" })
  Display.outputs = saved_outputs
  H.contains(hd_blocks, "scale 1", "1080p auto scale emits 100% explicitly")
end

tests["notification repeat policies, build drift and DND suppression work"] = function()
  local N = require("signal.notifications")
  local BuildInfo = require("signal.build_info")
  local upstream_only = BuildInfo.evaluate({
    installed_head = "aaaaaaa111", upstream_head = "bbbbbbb222",
    upstream_ref = "origin/main", upstream_ahead = 2,
  })
  H.ok(not upstream_only.stale,
    "upstream commits alone belong to the update notice, not build drift")
  local local_drift = BuildInfo.evaluate({
    installed_head = "aaaaaaa111", local_head = "ccccccc333",
    local_ahead = 1,
  })
  H.ok(local_drift.stale, "local checkout divergence detected")
  H.contains(table.concat(local_drift.reasons, " "),
    "local checkout has 1 commit since the installed build",
    "local commit drift reason")
  H.ok(not BuildInfo.evaluate({
    installed_head = "same", local_head = "same", local_ahead = 0,
  }).stale, "matching local build is current")
  local patch_drift = BuildInfo.evaluate({
    installed_head = "same", local_head = "same", local_ahead = 0,
    niri_matches = false,
  })
  H.ok(patch_drift.stale, "patched-Niri binary drift detected")
  H.contains(table.concat(patch_drift.reasons, " "), "Niri patch changed",
    "Niri patch drift reason")
  H.ok(not BuildInfo.evaluate({
    installed_head = "same", local_head = "same", local_ahead = 0,
    niri_matches = true,
  }).stale, "matching Niri patch is current")

  local settings = N.settings({})
  local build_state = {}
  local sent_count = 0
  local function send()
    sent_count = sent_count + 1
    return true
  end
  local stale_build = { stale = true, reasons = { "checkout changed" } }
  H.ok(N.check_build(100, settings, build_state, {
    build_info = stale_build, send = send, session = "session-a",
  }), "stale build notifies")
  H.ok(not N.check_build(101, settings, build_state, {
    build_info = stale_build, send = send, session = "session-a",
  }), "stale build stays quiet in the same login session")
  H.ok(N.check_build(102, settings, build_state, {
    build_info = stale_build, send = send, session = "session-b",
  }), "stale build re-notifies next login")
  H.ok(not N.check_build(103, settings, build_state, {
    build_info = { stale = false }, send = send, session = "session-b",
  }), "fresh build clears session latch")
  H.eq(build_state.build_notified_session, nil, "build latch cleared")

  local fs_state = {}
  local fs_list = { {
    mountpoint = "/", percent = 95, avail = 1000, inode_percent = 50,
  } }
  local t = 1000
  H.eq(N.check_filesystem(t, settings, fs_state, {
    filesystems = fs_list, send = send,
  }), 1, "persistent disk alert initially notifies")
  H.eq(N.check_filesystem(t + 10, settings, fs_state, {
    filesystems = fs_list, send = send,
  }), 0, "persistent disk alert stays quiet immediately")
  H.eq(N.check_filesystem(t + N.REPEAT_SECONDS.filesystem + 1, settings,
    fs_state, { filesystems = fs_list, send = send }), 1,
    "persistent disk alert reappears after cooldown")

  local mem_state = {}
  local memory = {
    used_percent = 95, total_kb = 1000, available_kb = 50, used_kb = 950,
    swap_total_kb = 0, swap_used_percent = 0,
  }
  H.ok(not N.check_memory(t, settings, mem_state, {
    memory = memory, send = send,
  }), "memory alert waits for sustain window")
  H.ok(N.check_memory(t + 60, settings, mem_state, {
    memory = memory, send = send,
  }), "memory alert fires after sustain window")
  H.ok(not N.check_memory(t + 100, settings, mem_state, {
    memory = memory, send = send,
  }), "memory alert stays quiet immediately")
  H.ok(N.check_memory(t + 60 + N.REPEAT_SECONDS.memory + 1, settings,
    mem_state, { memory = memory, send = send }),
    "memory alert reappears after cooldown")

  local batt_state = {}
  local low_battery = { discharging = true, capacity = 19, plugged = false }
  H.ok(N.check_battery(t, settings, batt_state, {
    summary = low_battery, send = send,
  }), "low battery starts alert")
  H.ok(not N.check_battery(t + 10, settings, batt_state, {
    summary = low_battery, send = send,
  }), "low battery stays quiet immediately")
  H.ok(N.check_battery(t + N.REPEAT_SECONDS.battery_low + 1, settings,
    batt_state, { summary = low_battery, send = send }),
    "low battery reappears after cooldown")

  local dnd_state = {}
  local dnd_sends = 0
  local original_dnd = N.dnd_enabled
  N.dnd_enabled = function() return true end
  local ok_tick = pcall(function()
    local before = sent_count
    N.tick(t, {
      raw = {},
      state = dnd_state,
      events = {},
      summary = low_battery,
      filesystems = fs_list,
      memory = memory,
      sensors = { { name = "cpu", temp_c = 99 } },
      update_state = { available = true, remote_head = "abc" },
      build_info = stale_build,
      send = function() dnd_sends = dnd_sends + 1; return true end,
    })
    H.eq(dnd_sends, 0, "DND suppresses every notification")
    H.eq(sent_count, before, "other senders untouched")
  end)
  N.dnd_enabled = original_dnd
  if not ok_tick then error("DND test failed", 0) end
  H.eq(next(dnd_state), nil, "DND does not advance notification latches")
end

tests["notifications daemon check sends once and persists dedupe state"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local config = tmp .. "/.config/signal-de"
    U.mkdir(config)
    local now = os.time()
    local start = now + 600
    local ics_path = tmp .. "/calendar.ics"
    assert(U.write(ics_path, table.concat({
      "BEGIN:VCALENDAR",
      "BEGIN:VEVENT",
      "UID:local-event-1",
      "SUMMARY:Team sync",
      "DTSTART:" .. os.date("%Y%m%dT%H%M%S", start),
      "DTEND:" .. os.date("%Y%m%dT%H%M%S", start + 1800),
      "END:VEVENT",
      "END:VCALENDAR",
      "",
    }, "\n")))
    assert(U.write(config .. "/accounts.json", Json.encode({
      accounts = { {
        id = "local", name = "Local", calendar_type = "local",
        calendar_url = "file://" .. ics_path,
      } },
    }) .. "\n"))

    local batt = tmp .. "/battery"
    U.mkdir(batt .. "/BAT0")
    assert(U.write(batt .. "/BAT0/type", "Battery\n"))
    assert(U.write(batt .. "/BAT0/capacity", "19\n"))
    assert(U.write(batt .. "/BAT0/status", "Discharging\n"))

    local meminfo = tmp .. "/meminfo"
    assert(U.write(meminfo, table.concat({
      "MemTotal:        1000000 kB",
      "MemFree:           10000 kB",
      "MemAvailable:      50000 kB",
      "SwapTotal:        100000 kB",
      "SwapFree:          50000 kB",
    }, "\n") .. "\n"))

    local thermal = tmp .. "/thermal"
    U.mkdir(thermal .. "/hwmon/hwmon0")
    U.mkdir(thermal .. "/thermal")
    assert(U.write(thermal .. "/hwmon/hwmon0/name", "k10temp\n"))
    assert(U.write(thermal .. "/hwmon/hwmon0/temp1_input", "95000\n"))

    local reboot_required = tmp .. "/reboot-required"
    assert(U.write(reboot_required, "*** System restart required ***\n"))
    U.mkdir(tmp .. "/.cache/signal-de")
    assert(U.write(tmp .. "/.cache/signal-de/update-state.json",
      Json.encode({
        phase = "idle", available = true, remote_head = "abc123",
        message = "2 updates available", checked_at = now,
      }) .. "\n"))
    local ok_head, _, head_out = U.run(
      "git -C " .. U.shell_quote(S.ROOT) .. " rev-parse HEAD 2>/dev/null",
      { log = "/dev/null" })
    assert(ok_head, "git fixture required")
    assert(U.write(tmp .. "/.cache/signal-de/installed-build.json",
      Json.encode({ head = U.trim(head_out) }) .. "\n"))
    assert(U.write(tmp .. "/.cache/signal-de/notifications-state.json",
      Json.encode({
        calendar_notified = {}, filesystem_notified = {}, inode_notified = {},
        memory_high_since = now - 120, thermal_high_since = now - 120,
      }) .. "\n"))

    local stub_dir = tmp .. "/stub"
    U.mkdir(stub_dir)
    local notify_log = tmp .. "/notify.log"
    write_stub(stub_dir .. "/notify-send", table.concat({
      "local f = assert(io.open(os.getenv('SIGNAL_NOTIFY_LOG'), 'a'))",
      "f:write(table.concat(arg, ' ') .. '\\n'); f:close()",
      "os.exit(0)",
    }, "\n") .. "\n")
    local df = tmp .. "/df-stub"
    write_stub(df, table.concat({
      "local inodes = false",
      "for _, a in ipairs(arg) do if a == '-i' then inodes = true end end",
      "if inodes then",
      "  print('Filesystem Type Inodes IUsed IFree IUse% Mounted on')",
      "  print('/dev/sda2 ext4 1000 950 50 95% /home')",
      "  print('/dev/sda1 vfat 0 0 0 - /boot/efi')",
      "  print('tmpfs tmpfs 1000 999 1 99% /run')",
      "else",
      "  print('Filesystem Type 1-blocks Used Available Capacity Mounted on')",
      "  print('/dev/sda2 ext4 100000000000 95000000000 5000000000 95% /home')",
      "  print('/dev/sda1 vfat 1000000000 960000000 40000000 96% /boot/efi')",
      "  print('tmpfs tmpfs 100000000000 99000000000 1000000000 99% /run')",
      "end",
    }, "\n") .. "\n")
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "SIGNAL_BATTERY_ROOT=" .. batt,
      "SIGNAL_MEMINFO_PATH=" .. meminfo,
      "SIGNAL_THERMAL_ROOT=" .. thermal,
      "SIGNAL_REBOOT_REQUIRED=" .. reboot_required,
      "SIGNAL_DF_BIN=" .. df,
      "SIGNAL_NOTIFY_LOG=" .. notify_log,
      "SIGNAL_NOTIFICATIONS_IGNORE_DND=1",
      "PATH=" .. stub_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
    })
    local bin = U.shell_quote(S.ROOT .. "/bin/signal-de-notifications")
    local ok1, _, out1 = U.run(env .. " timeout 20 " .. bin .. " --check",
      { log = "/dev/null" })
    if not ok1 then
      error("notification check failed:\n" .. tostring(out1), 0)
    end
    H.contains(out1, "calendar notifications: 1", "calendar reminder sent")
    H.contains(out1, "battery notification: true", "battery alert sent")
    H.contains(out1, "filesystem notifications: 3",
      "space and inode alerts sent for real mounts")
    H.contains(out1, "memory notification: true", "memory alert sent")
    H.contains(out1, "thermal notification: true", "thermal alert sent")
    H.contains(out1, "update notification: true", "update alert sent")
    H.contains(out1, "restart notification: true", "restart alert sent")
    H.contains(out1, "build notification: false", "fresh build fixture quiet")
    local log1 = assert(U.read(notify_log))
    H.contains(log1, "Team sync", "event title sent")
    H.contains(log1, "Battery low", "battery alert title sent")
    H.contains(log1, "19% remaining", "battery percentage sent")
    H.contains(log1, "/home is 95% full", "home disk alert sent")
    H.contains(log1, "/boot/efi is 96% full", "efi disk alert sent")
    H.contains(log1, "/home is 95% inodes used", "home inode alert sent")
    H.contains(log1, "High memory usage", "memory alert title sent")
    H.contains(log1, "95% used", "memory percentage sent")
    H.contains(log1, "High CPU temperature", "thermal alert title sent")
    H.contains(log1, "95°C on k10temp", "thermal sensor reading sent")
    H.contains(log1, "Signal update available", "update alert title sent")
    H.contains(log1, "2 updates available", "update details sent")
    H.contains(log1, "Restart required", "restart alert title sent")
    H.not_contains(log1, "/run is 99% full", "tmpfs mount ignored")
    local lines1 = 0
    for _ in log1:gmatch("[^\n]+") do lines1 = lines1 + 1 end
    H.eq(lines1, 9, "one notification per alert type/mount")

    local ok2, _, out2 = U.run(env .. " timeout 20 " .. bin .. " --check",
      { log = "/dev/null" })
    if not ok2 then
      error("second notification check failed:\n" .. tostring(out2), 0)
    end
    H.contains(out2, "calendar notifications: 0", "calendar deduped")
    H.contains(out2, "battery notification: false", "battery deduped")
    H.contains(out2, "filesystem notifications: 0", "filesystems deduped")
    H.contains(out2, "memory notification: false", "memory deduped")
    H.contains(out2, "thermal notification: false", "thermal deduped")
    H.contains(out2, "update notification: false", "update deduped")
    H.contains(out2, "restart notification: false", "restart deduped")
    H.contains(out2, "build notification: false", "build quiet")
    local log2 = assert(U.read(notify_log))
    local lines2 = 0
    for _ in log2:gmatch("[^\n]+") do lines2 = lines2 + 1 end
    H.eq(lines2, lines1, "second check sends no duplicates")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["wallpaper library copies hashed files and never scans its directory"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local src = fixture_image(tmp, "library-source.webp")
    assert(U.exists(src), "fixture image missing")
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local T = require("signal.theme")
      local WP = require("signal.wallpapers")
      WP.spawn_prepare_path = function() end
      local src = os.getenv("TEST_WP_SRC")
      local ok, dest = WP.add(src)
      assert(ok, tostring(dest))
      assert(dest ~= src, "add must copy the file")
      assert(dest:sub(1, #WP.DIR + 1) == WP.DIR .. "/", "copy lives in hidden library")
      assert(U.exists(dest), "copied file exists")
      local ok2, dest2 = WP.add(src)
      assert(ok2 and dest2 == dest, "same source reuses hash-named copy")
      local list = WP.list("")
      assert(#list == 1 and list[1] == dest, "manifest lists one copy")
      local stray = WP.DIR .. "/stray.png"
      assert(U.write(stray, "not listed"))
      list = WP.list("")
      assert(#list == 1, "unlisted directory files are not scanned")
      local spec = {
        card_px_w = 100, card_px_h = 50, screen_px_w = 400,
        mode = "fill", bg = "#112233",
      }
      assert(not WP.card_thumbnails_ready(dest, spec),
        "card variants start missing")
      for _, factor in ipairs(WP.CARD_MIP_FACTORS) do
        local p = assert(WP.card_thumbnail_path(dest, spec, factor))
        assert(U.write(p, "x"), "seed card variant")
      end
      assert(WP.card_thumbnails_ready(dest, spec),
        "all selector card variants detected")
      assert(WP.remove(dest), "remove succeeds")
      assert(not U.exists(dest), "removed file deleted")
      assert(#WP.list("") == 0, "manifest emptied")
      assert(not WP.remove(dest), "removing missing entry fails")
      print("LIBRARY_OK")
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "TEST_WP_SRC=" .. src,
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then error("wallpaper library test failed:\n" .. tostring(out), 0) end
    H.contains(out, "LIBRARY_OK", "library copy/list/remove contract")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["cache cleanup removes orphaned wallpaper, theme, icon, and login caches"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local asset1 = fixture_image(tmp, "cleanup-source-1.webp")
    local asset2 = fixture_image(tmp, "cleanup-source-2.webp")
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local T = require("signal.theme")
      local WP = require("signal.wallpapers")
      local Auto = require("signal.autotheme")
      local IconDyn = require("signal.icon_theme_dynamic")
      local Cleanup = require("signal.cleanup")
      WP.spawn_prepare_path = function() end
      local T_ = require("signal.theme")
      T_.conf_path()
      local ok1, live = WP.add(os.getenv("TEST_WP_SRC1"))
      local ok2, gone = WP.add(os.getenv("TEST_WP_SRC2"))
      assert(ok1 and ok2, "add fixtures")
      local live_sha = WP.sha1(live)
      local gone_sha = WP.sha1(gone)
      T_.set_many({ wallpaper = live, theme_mode = "manual" })
      -- Simulate manual deletion from the wallpaper library (manifest stale).
      assert(U.exists(gone))
      os.remove(gone)
      local orphan_sha = string.rep("a", 40)
      local wrap = S.CACHE .. "/wallpapers"
      local live_dir = wrap .. "/" .. live_sha
      local gone_dir = wrap .. "/" .. gone_sha
      local orphan_dir = wrap .. "/" .. orphan_sha
      U.mkdir(live_dir); U.mkdir(gone_dir); U.mkdir(orphan_dir)
      U.mkdir(live_dir .. "/theme-cache-bad")
      U.mkdir(live_dir .. "/theme-cache-good")
      assert(U.write(live_dir .. "/theme-cache-good/.ready", "ok\n"))
      assert(U.write(gone_dir .. "/palette-dark-default.conf", "x"))
      assert(U.write(orphan_dir .. "/display.jpg", "x"))
      -- Login backgrounds: one valid, one orphan, in both the legacy
      -- baked-disc naming and the current scaled-wallpaper naming.
      local lb = S.HOME .. "/.signal-de-login-bg"
      U.mkdir(lb)
      local live_prefix = live_sha:sub(1, 12)
      local orphan_prefix = orphan_sha:sub(1, 12)
      assert(U.write(lb .. "/login-glass10-" .. live_prefix ..
        "-fill-100x100-111111-dark.jpg", "x"))
      assert(U.write(lb .. "/login-glass10-" .. orphan_prefix ..
        "-fill-100x100-111111-dark.jpg", "x"))
      assert(U.write(lb .. "/login-" .. live_prefix ..
        "-display-v2-fill-100x100-111111.jpg", "x"))
      assert(U.write(lb .. "/login-" .. orphan_prefix ..
        "-display-v2-fill-100x100-111111.jpg", "x"))
      -- Dynamic icon theme caches: active signature plus orphan/stale child.
      T = require("signal.theme")
      local t = T.load()
      local appearance = t.appearance == "light" and "light" or "dark"
      local _, sig = IconDyn.cache_dir(appearance,
        IconDyn.palette_from_theme(t))
      local sig_dir = S.CACHE .. "/icon-themes/" .. sig
      local want_theme = IconDyn.NAMES[appearance]
      U.mkdir(sig_dir .. "/" .. want_theme)
      assert(U.write(sig_dir .. "/" .. want_theme .. "/index.theme", "x"))
      U.mkdir(sig_dir .. "/Signal-Dynamic-Stale")
      U.mkdir(S.CACHE .. "/icon-themes/deadbeef/Signal-Dynamic-Dark")
      -- Stale worker pid and missing-manifest marker.
      assert(U.write(S.CACHE .. "/prepare-" .. gone_sha .. ".pid", "999999\n"))
      assert(U.write(S.CACHE .. "/wallpaper-preview.done", "x"))
      os.execute("touch -d '2 hours ago' " ..
        U.shell_quote(S.CACHE .. "/wallpaper-preview.done"))
      -- Optional outputs: remove when the app is unavailable, keep otherwise.
      local Features = require("signal.features")
      Features.register("flectar-mail", function() return false end)
      Features.register("firefox", function() return true end)
      local flectar_path = S.USER_CONFIG .. "/flectar-theme.conf"
      assert(U.write(flectar_path,
        "# Generated by signal-de-theme from ~/.config/signal-de/theme.conf; do not edit.\n"))
      local firefox_path = S.USER_CONFIG .. "/firefox/userChrome.css"
      U.mkdir(S.USER_CONFIG .. "/firefox")
      assert(U.write(firefox_path,
        "/* Generated by signal-de-theme — edit theme.conf */\n"))
      -- Dry run must not delete anything.
      local dry_logs = {}
      Cleanup.run(function(line) dry_logs[#dry_logs + 1] = line end,
        { dry_run = true })
      assert(U.exists(gone_dir), "dry run keeps orphan cache")
      assert(U.exists(sig_dir .. "/Signal-Dynamic-Stale"),
        "dry run keeps stale child")
      -- Real cleanup.
      local logs = {}
      local ok, total = Cleanup.run(function(line)
        logs[#logs + 1] = line
      end, { dry_run = false })
      assert(ok and total > 0, "cleanup ran")
      assert(U.exists(live_dir), "live wallpaper cache kept")
      assert(U.exists(live_dir .. "/theme-cache-good/.ready"))
      assert(not U.exists(live_dir .. "/theme-cache-bad"),
        "incomplete theme cache removed")
      assert(not U.exists(gone_dir), "manually deleted wallpaper cache removed")
      assert(not U.exists(orphan_dir), "orphan hash cache removed")
      assert(U.exists(lb .. "/login-glass10-" .. live_prefix ..
        "-fill-100x100-111111-dark.jpg"), "valid login background kept")
      assert(not U.exists(lb .. "/login-glass10-" .. orphan_prefix ..
        "-fill-100x100-111111-dark.jpg"), "orphan login background removed")
      assert(U.exists(lb .. "/login-" .. live_prefix ..
        "-display-v2-fill-100x100-111111.jpg"), "valid scaled login wallpaper kept")
      assert(not U.exists(lb .. "/login-" .. orphan_prefix ..
        "-display-v2-fill-100x100-111111.jpg"), "orphan scaled login wallpaper removed")
      assert(U.exists(sig_dir .. "/" .. want_theme .. "/index.theme"),
        "active icon theme cache kept")
      assert(not U.exists(sig_dir .. "/Signal-Dynamic-Stale"),
        "unexpected icon theme entry removed")
      assert(not U.exists(S.CACHE .. "/icon-themes/deadbeef"),
        "orphan icon theme cache removed")
      assert(not U.exists(S.CACHE .. "/prepare-" .. gone_sha .. ".pid"),
        "orphan prepare pid removed")
      assert(not U.exists(S.CACHE .. "/wallpaper-preview.done"),
        "stale preview marker removed")
      assert(not U.exists(flectar_path),
        "generated output removed for unavailable optional app")
      assert(U.exists(firefox_path),
        "generated output kept when optional app is available")
      local list = WP.list("")
      assert(#list == 1 and list[1] == live,
        "manifest pruned to existing wallpaper")
      local text = table.concat(logs, "\n")
      assert(text:find("cache cleanup:", 1, true), "cleanup summary logged")
      print("CLEANUP_OK")
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "TEST_WP_SRC1=" .. asset1,
      "TEST_WP_SRC2=" .. asset2,
    })
    local ok, _, out = U.run(env .. " timeout 30 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then error("cleanup test failed:\n" .. tostring(out), 0) end
    H.contains(out, "CLEANUP_OK", "orphan cache cleanup contract")
    local installer = assert(U.read(S.ROOT .. "/lib/installer/main.lua"))
    H.contains(installer, 'require("signal.cleanup").run(print',
      "installer update runs cache cleanup")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["first install bootstraps three random Wallz wallpapers with palettes"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local asset1 = fixture_image(tmp, "bootstrap-source-1.webp")
    local asset2 = fixture_image(tmp, "bootstrap-source-2.webp")
    local asset3 = fixture_image(tmp, "bootstrap-source-3.webp")
    local code = [[
      local U = require("signal.util")
      local T = require("signal.theme")
      local WP = require("signal.wallpapers")
      local Wallz = require("signal.wallz")
      WP.spawn_prepare_path = function() end
      local picks = {
        os.getenv("TEST_WP_SRC1"),
        os.getenv("TEST_WP_SRC2"),
        os.getenv("TEST_WP_SRC3"),
      }
      Wallz.available = function() return true end
      Wallz.random_paths = function(n)
        local out = {}
        for i = 1, math.min(n, #picks) do out[i] = picks[i] end
        return out
      end
      local ok, first = WP.install_defaults(function() end, { first_install = true })
      assert(ok, tostring(first))
      local list = WP.list("")
      assert(#list == 3, "three wallpapers installed: " .. tostring(#list))
      for _, p in ipairs(list) do
        assert(p:sub(1, #WP.DIR + 1) == WP.DIR .. "/", "inside hidden library")
        assert(U.exists(p), "wallpaper copied")
      end
      assert(T.load_raw().wallpaper == list[1], "first random wallpaper selected")
      assert(WP.install_defaults(function() end, { first_install = false }))
      assert(#WP.list("") == 3, "later installs do not add more random wallpapers")
      print("BOOTSTRAP_OK")
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "TEST_WP_SRC1=" .. asset1,
      "TEST_WP_SRC2=" .. asset2,
      "TEST_WP_SRC3=" .. asset3,
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then error("wallpaper bootstrap test failed:\n" .. tostring(out), 0) end
    H.contains(out, "BOOTSTRAP_OK", "three random copies and selection")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Wallz catalog groups folders and the browser/minus controls are wired"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local fake = tmp .. "/wallz"
    U.mkdir(fake .. "/Synth Wave")
    U.mkdir(fake .. "/Sci-fi")
    U.mkdir(fake .. "/.hidden")
    assert(U.write(fake .. "/Synth Wave/02. Synth Wave.png", "x"))
    assert(U.write(fake .. "/Synth Wave/01. Synth Wave.jpg", "x"))
    assert(U.write(fake .. "/Sci-fi/01. Sci-fi.jpg", "x"))
    assert(U.write(fake .. "/.hidden/ignore.png", "x"))
    assert(U.write(fake .. "/wallz.jpg", "x"))
    local code = [[
      local Wallz = require("signal.wallz")
      Wallz.DIR = os.getenv("TEST_WALLZ_DIR")
      local groups = Wallz.catalog()
      assert(#groups == 2, "two visible folders")
      assert(groups[1].name == "Sci-fi" and groups[2].name == "Synth Wave",
        "folders sorted")
      assert(#groups[2].images == 2, "folder images collected")
      assert(groups[2].images[1].name == "01. Synth Wave.jpg", "images sorted")
      local picks = Wallz.random_paths(2)
      assert(#picks == 2 and picks[1] ~= picks[2], "random picks unique")
      local S = require("signal")
      local U = require("signal.util")
      local old = S.CACHE .. "/wallz-thumbs/old-version"
      local cur = S.CACHE .. "/wallz-thumbs/" .. Wallz.version()
      U.mkdir(old); U.mkdir(cur)
      assert(U.write(old .. "/stale.jpg", "x"))
      assert(U.write(cur .. "/keep.jpg", "x"))
      Wallz.prune_thumbnails()
      assert(not U.exists(old), "old thumbnail version pruned")
      assert(U.exists(cur .. "/keep.jpg"), "current thumbnails kept")
      print("WALLZ_OK")
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "TEST_WALLZ_DIR=" .. fake,
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then error("Wallz catalog test failed:\n" .. tostring(out), 0) end
    H.contains(out, "WALLZ_OK", "catalog parser")
    local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
    H.contains(gui, 'local wallpaper_card = card(box, "Wallpaper")',
      "Appearance has the consolidated top Wallpaper section")
    H.contains(gui, "All you need to do is select your inspiration",
      "Wallpaper section explains the generated appearance")
    H.contains(gui, 'styled_button("Select"', "Wallpaper section has Select button")
    local browser = assert(U.read(S.ROOT ..
      "/lib/settings/wallpaper_browser.lua"))
    H.contains(browser, "COLS = 3", "browser uses three preview columns")
    H.contains(browser, "Install selected", "browser has install button")
    H.contains(browser, 'label = "From File"', "browser has From File button")
    local from_pack = assert(browser:find("footer:pack_start(from_file_btn", 1, true))
    local install_pack = assert(browser:find("footer:pack_start(install_btn", 1, true))
    H.ok(from_pack < install_pack, "From File sits to the left of Install selected")
    H.contains(browser, "signal-de-file-picker",
      "browser From File launches the current file picker")
    H.contains(browser, "WP.add(path)",
      "browser From File copies the chosen image into the library")
    H.contains(browser, 'lgi.require("GtkLayerShell", "0.1")',
      "wallpaper installer uses layer-shell surfaces")
    H.contains(browser, 'GtkLayerShell.set_namespace(win, "signal-de-wallpapers")',
      "wallpaper installer uses the overlay namespace above the blur mask")
    H.contains(browser, "GtkLayerShell.set_layer(win, GtkLayerShell.Layer.OVERLAY)",
      "wallpaper installer sits in the overlay layer above blur masking")
    H.contains(browser, "GtkLayerShell.set_keyboard_mode(win, GtkLayerShell.KeyboardMode.EXCLUSIVE)",
      "wallpaper installer takes exclusive keyboard focus above the mask")
    H.contains(browser, "GtkLayerShell.set_exclusive_zone(win, -1)",
      "wallpaper installer reserves no exclusive output edge")
    H.contains(browser, 'add_class("sig-layer-panel")',
      "wallpaper installer centers its panel over a transparent overlay")
    H.contains(browser, "owns_mask = opts.owns_mask == true",
      "direct Settings opener can own the shared blur mask")
    H.contains(browser, "if owns_mask then pcall(Fade.blur_mask_out) end",
      "blur mask releases when a mask-owning installer closes")
    H.contains(browser, 'install_btn:set_label("Install selected (" .. tostring(selected_count) .. ")")',
      "Install selected button shows the selected wallpaper count")
    H.contains(browser, 'install_btn:set_label("Install selected")',
      "Install selected button clears the count when none are selected")
    H.contains(browser, "local function focus_grid()",
      "wallpaper library grid can be focused from the filter or on open")
    H.contains(browser, "area.on_key_press_event = function(_, event) return handle_key(event) end",
      "focused library grid receives keyboard navigation directly")
    H.contains(browser, "elseif k == Gdk.KEY_space then toggle_focus()",
      "space toggles selection of the focused wallpaper")
    H.contains(browser, "if k == Gdk.KEY_Left then move_focus(-1, 0)",
      "arrow keys move wallpaper library focus")
    H.contains(browser, "elseif k == Gdk.KEY_slash and not search:has_focus()",
      "slash moves keyboard focus to the wallpaper filter")
    H.contains(browser, "if k == Gdk.KEY_Down then\n      focus_grid()",
      "Down from the filter enters the focused wallpaper grid")
    H.contains(browser, "focus_grid()\n    area:queue_draw()",
      "installer opens with keyboard focus on the library grid")
    H.contains(browser, "Wallz.hash_index()",
      "browser filters installed wallpapers using hashes")
    H.contains(browser, "installed[hash]", "browser skips installed hashes")
    H.contains(browser, "All Wallz wallpapers are already installed",
      "browser handles fully installed catalog")
    local wp = assert(U.read(S.ROOT .. "/lib/signal/wallpapers.lua"))
    H.contains(wp, 'base:match("^([0-9a-fA-F]+)%.[^.]+$")',
      "library hash filenames avoid re-hashing")
    H.contains(wp, "CARD_HEIGHT_RATIO = 0.26", "wallpaper cards are smaller")
    H.contains(wp, "CARD_MIP_FACTORS = { 1.0, 0.95, 0.9, 0.85, 0.8 }",
      "card mip factors include half-step hover sizes")
    H.contains(wp, "M.prepare_card_thumbnails(src, card_spec)",
      "wallpaper prepare pre-generates selector cards")
    H.contains(wp, "local have_cards = M.card_thumbnails_ready(p, card_spec)",
      "pending prepare checks selector card variants")
    local sel = assert(U.read(S.ROOT .. "/lib/wallpaper_selector/gui.lua"))
    H.contains(sel, "TARGET_ZOOM_FRAMES = 15",
      "selector zoom targets 15 frames at 60 Hz")
    H.contains(sel, "load_thumb(wallpapers[entry.i])",
      "selector loads only visible thumbnails")
    H.contains(sel, "card_px_w", "selector requests device-resolution cards")
    H.contains(sel, "device_scale", "selector accounts for GTK scale factor")
    H.contains(sel, "WP.CARD_HEIGHT_RATIO", "selector uses shared card sizing")
    H.contains(sel, "WP.card_thumbnail_path(path, card_spec, factor)",
      "selector loads pre-generated neighbor thumbnails from cache")
    assert(not sel:find("local dim = math.min", 1, true),
      "selector removed per-card dim overlay")
    assert(not sel:find("absd < 0.06", 1, true),
      "selector removed per-card border strokes")
    H.contains(sel, "MAX_VISIBLE_CARDS = 5",
      "selector shows five wallpapers at once")
    H.contains(sel, "card_step = card_w * 0.60",
      "five-card deck fits across the screen")
    H.contains(sel, "local scale = 1.0",
      "selector uses discrete position-based card sizes")
    H.contains(sel, "if mips and mips[scale] then",
      "selector blits the exact cached card size without zoom resampling")
    H.contains(sel, "next half-step cached size up",
      "hover increases card size by a half step without intermediate frames")
    H.contains(sel, "if i ~= selected then scale = 0.8 end",
      "two-wallpaper mode skips the carousel")
    H.contains(sel, "for i = 1, n do slots[i] = i - selected end",
      "deck uses linear order without wrapping")
    H.contains(sel, "math.max(1, math.min(n, selected + delta))",
      "selection stops at the ends instead of wrapping")
    H.contains(sel, 'kind == "die"', "selector has a random die button")
    H.contains(sel, "select_random", "selector supports random selection")
    H.contains(sel, "random_hit", "selector wires random button clicks")
    H.contains(sel, "if preview_loading then",
      "selector disables controls as soon as preview loading starts")
    H.contains(sel, "local CONTROLS_FADE_OUT_DURATION = Fade.THEME_FADE_OUT_MS / 1000",
      "round controls fade out on the fade-to-black timing")
    H.contains(sel, "local CONTROLS_FADE_IN_DURATION = Fade.THEME_FADE_IN_MS / 1000",
      "round controls fade in on the reveal timing")
    H.contains(sel, "local controls_fade_duration = CONTROLS_FADE_OUT_DURATION",
      "control fades track their fade-out/fade-in duration")
    H.contains(sel, "local function animate_controls_alpha(target)",
      "round controls animate their opacity")
    H.contains(sel, "preview_loading = true\n    hover_card_index = nil\n    start_loading_indicator()",
      "prepare phase keeps the round controls visible until apply starts")
    H.contains(sel, "if ok_fade and ev then faded = true end\n    animate_controls_alpha(0)",
      "round controls fade out synchronized with the fade to black")
    H.contains(sel, "Fade.action({ \"signal-fade-in\" })\n      preview_niri_held = false\n      animate_controls_alpha(1)",
      "round controls fade in synchronized with the reveal fade-in")
    H.contains(sel, "if preview_loading and preview_show_dots and controls_alpha <= 0.001 then",
      "preparing spinner waits for the controls to finish fading out")
    H.contains(sel, "local control_alpha = controls_alpha * (disabled and 0.5 or 1)",
      "control drawing respects the fade-in/out opacity")
    H.contains(sel, "apply_preview_theme_early(path)",
      "selector previews target accent on the loading indicator early")
    H.contains(sel, "local function apply_preview_theme_early(path, opts)",
      "selector cached-palette helper returns cache hits and redraws")
    H.contains(sel, "return apply_preview_theme_early(path)",
      "selected palette helper adopts a cached target palette")
    H.contains(sel, "local function selected_palette_path()",
      "selector resolves desktop/lockscreen palette targets")
    H.ok(select(2, sel:gsub("apply_selected_palette%(%)", "")) >= 2,
      "preview completion and spinner hooks apply cached palettes")
    H.contains(sel, "apply_selected_palette()\n      preview_show_dots = true",
      "preparing spinner refreshes the cached target palette before appearing")
    assert(not sel:find("apply_selected_palette()\n    area:queue_draw()\n    preview_selected_if_needed()", 1, true),
      "selection/tab/refresh palette changes wait for the debounced preview")
    assert(not sel:find("selected = new_sel\n    tab_selected[active_tab] = selected\n    apply_selected_palette()", 1, true),
      "card selection waits for the preview debounce before recoloring controls")
    H.contains(sel, "Preparing theme…",
      "selector names background theme generation under the spinner")
    H.contains(sel, "close_keep_selection = apply_selected",
      "Escape and outside click keep the selected wallpaper")
    H.contains(sel, "local select_only = opts.select_only == true",
      "selector supports select-only mode")
    H.contains(sel, "close_keep_selection = apply_selected",
      "Escape/outside click/Enter/click-selected all confirm selection")
    H.contains(sel, "local double_click = select_only and last_card_click",
      "select-only mode confirms a double-click on a nearby card")
    H.contains(sel, "not select_only and { x = plus_x",
      "select-only mode hides the add control")
    H.contains(sel, "not select_only and { x = minus_x",
      "select-only mode hides the remove control")
    H.contains(sel, "draw_round_control(random_x, random_hover and not random_disabled, \"die\",",
      "select-only mode keeps the random die control")
    local sel_cli = assert(U.read(S.ROOT .. "/lib/cli/wallpaper_selector.lua"))
    H.contains(sel_cli, "--select-only", "selector CLI exposes select-only mode")
    H.contains(sel_cli, "--result-file", "select-only CLI writes a result file")
    H.contains(sel_cli, 'UI.close("wallpapers")',
      "select-only CLI avoids closing Settings while picking")
    H.contains(sel_cli, "write_result(result_file, picked or \"\")",
      "selector CLI returns the chosen wallpaper path")
    assert(not sel_cli:find("restore the original", 1, true),
      "selector CLI no longer restores the original wallpaper")
    assert(not sel_cli:find("wait_restore", 1, true),
      "selector CLI drops cancel-restore path")
    H.contains(sel, "local a_sel, b_sel = a.i == selected, b.i == selected",
      "active wallpaper is drawn on top of neighbors")
    H.contains(sel, "PREVIEW_SETTLE_MS = 600",
      "selector debounces wallpaper/theme preview loads")
    assert(not sel:find("WP.spawn_prepare_path", 1, true),
      "flying through cards does not spawn full wallpaper prepares")
    local selector = assert(U.read(S.ROOT ..
      "/lib/wallpaper_selector/gui.lua"))
    H.contains(selector, "remove_selected", "selector has remove action")
    H.contains(selector, "minus_hit", "selector draws minus control")
    H.contains(selector, "WP.remove(path)", "selector removes library wallpaper")
    H.contains(selector, 'text = "Desktop"', "selector has Desktop tab")
    H.contains(selector, 'text = "Lockscreen"', "selector has Lockscreen tab")
    H.contains(selector, "local tab_gap = math.max(4, math.floor(spacing * 2 + 0.5))",
      "Desktop/Lockscreen tabs are separated by twice the theme spacing")
    H.contains(selector, "tab_selected", "selector tracks separate tab selections")
    H.contains(selector, "switch_tab(tab_id)", "tabs switch the selector stack")
    H.contains(selector, 'label_text = "Use Desktop"',
      "Lockscreen tab has Use Desktop switch")
    H.contains(selector, "toggle_lock_use_desktop",
      "Use Desktop switch toggles login_use_desktop")
    H.contains(selector, "local DECK_DISABLED_ALPHA = 0.25",
      "Use Desktop fades the lockscreen scroller to 25% opacity (75% transparent)")
    H.contains(selector, "local DECK_FADE_DURATION = 0.18",
      "scroller enable/disable uses an eased opacity fade")
    H.contains(selector, "alpha = alpha * deck_alpha",
      "card rendering applies only the disabled deck fade, keeping normal cards opaque")
    H.not_contains(selector, "CARD_ALPHA",
      "selector wallpapers are not globally transparent")
    H.contains(selector, "local function deck_input_disabled()",
      "Use Desktop disables lockscreen deck input")
    H.ok(select(2, selector:gsub("if deck_input_disabled%(%) or preview_loading or preview_job_active then return end", "")) >= 3,
      "selection, random and navigation are locked while a preview prepares/applies")
    H.contains(selector, "if deck_input_disabled() or preview_loading or preview_job_active then\n          return true",
      "clicking a wallpaper during preview is swallowed without changing selection")
    H.contains(selector, "if not deck_input_disabled() and not preview_loading and not preview_job_active then",
      "wallpaper hover is disabled during preview")
    H.contains(selector, "hover_card_index = nil\n    start_loading_indicator()",
      "preview start clears card hover state")
    H.ok(select(2, selector:gsub("if deck_input_disabled%(%) or preview_loading or preview_job_active then return end", "")) >= 3,
      "selection, random and navigation are disabled while Use Desktop is on or previewing")
    H.contains(selector, "if not deck_input_disabled() then select_random() end",
      "random control is inert while Use Desktop is on")
    H.contains(selector, "if deck_input_disabled() or preview_loading or preview_job_active then",
      "disabled lockscreen cards swallow clicks instead of closing the selector")
    H.contains(selector, "if not deck_input_disabled() and not preview_loading and not preview_job_active then",
      "disabled lockscreen cards ignore pointer hover")
    H.contains(selector, "if random_hit and not deck_input_disabled() then",
      "random button ignores hover while Use Desktop is on")
    H.contains(selector, "local function deck_alpha_for(tab, use_desktop, only_select)",
      "scroller opacity target follows the active tab and Use Desktop state")
    H.contains(selector, "animate_deck_alpha(deck_alpha_for(active_tab, lock_use_desktop, select_only))",
      "tab switches and Use Desktop toggles animate scroller opacity")
    H.contains(selector, "alpha = alpha * deck_alpha",
      "wallpaper cards render with the scroller opacity fade")
    H.contains(selector, "local sw_h, sw_w, sw_knob = UIKit.toggle_size(m.base_font, spacing)",
      "Use Desktop switch uses the shared Cairo toggle geometry")
    H.contains(selector, "UIKit.draw_toggle(cr, switch_toggle, lock_use_desktop, t, {",
      "Use Desktop switch uses the shared Cairo toggle renderer")
    H.contains(selector, "local total_w = lw + spacing + sw_w",
      "Use Desktop lays out label left and toggle right like other toggles")
    H.contains(selector, "local switch_toggle = nil",
      "Use Desktop tracks the switch hover rect separately from its click row")
    H.contains(selector, "preview_job_target", "previews track desktop vs lockscreen target")
    H.contains(selector, "open_gallery", "plus opens the Wallz gallery")
    H.contains(selector, 'require, "settings.wallpaper_browser"',
      "selector opens the existing Install/Wallz gallery")
    assert(not selector:find("bin/signal-de-file-picker", 1, true),
      "selector no longer launches the file picker directly")
    local sel_cli2 = assert(U.read(S.ROOT .. "/lib/cli/wallpaper_selector.lua"))
    H.contains(sel_cli2, "--preview-target",
      "selector preview workers receive a wallpaper target")
    H.contains(sel_cli2, "lockscreen_desktop",
      "selector supports Use Desktop lockscreen previews")
    H.contains(sel_cli2, "login_use_desktop",
      "selector persists Use Desktop and lockscreen settings")
    local wallpaper_cli = assert(U.read(S.ROOT .. "/lib/cli/wallpaper.lua"))
    H.contains(wallpaper_cli, "--preview-target",
      "wallpaper preview worker accepts desktop/lockscreen targets")
    H.contains(wallpaper_cli, "render_fn = function() return T.render_lock() end",
      "lockscreen preview worker uses the lock-only renderer")
    local picker_bin = assert(U.read(S.ROOT .. "/bin/signal-de-file-picker"))
    H.contains(picker_bin, 'cli = "file_picker"', "file picker bin delegates to CLI")
    local picker_cli = assert(U.read(S.ROOT .. "/lib/cli/file_picker.lua"))
    H.contains(picker_cli, "result_file", "picker CLI supports result file")
    H.contains(picker_cli, "start = S.HOME", "picker defaults to home directory")
    local picker_gui = assert(U.read(S.ROOT .. "/lib/file_picker/gui.lua"))
    H.contains(picker_gui, "function M.run(opts)", "picker GUI module exists")
    H.contains(picker_gui, 'namespace = "signal-de-file-picker"',
      "picker uses its own layer surface")
    H.contains(picker_gui, "file-picker-thumbs",
      "picker caches previews outside wallpaper caches")
    H.contains(picker_gui, "schedule_thumb_debounced",
      "picker debounces thumbnail loading while navigating")
    H.contains(picker_gui, "visible_thumb_keys",
      "picker drops stale offscreen thumbnail jobs")
    H.contains(picker_gui, "normalize_start", "picker validates start directory")
    local settings_gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
    H.contains(gui, "state.external_picker = false",
      "Settings has external-picker protection state")
    H.contains(gui, 'render = "lock"',
      "Lock/login wallpaper changes use the lock-only renderer descriptor")
    H.contains(gui, 'opts.render_mode == "lock"',
      "Settings maps the lock renderer mode to theme.render_lock")
    H.contains(gui, "T.set_raw_override(state.original_raw)",
      "Reset restores the draft from the committed snapshot without touching files")
    H.contains(settings_gui, 'styled_button("Select"', "Select launches wallpapers")
    local theme = assert(U.read(S.ROOT .. "/lib/signal/theme.lua"))
    H.contains(theme, "local actual = gsettings_get(schema_key)",
      "gsettings sync verifies live values instead of trusting cache")
    H.contains(theme, "function M.render_lock()",
      "lock-only theme renderer exists")
    H.contains(theme, "LOCK_TEMPLATES[pair[3]] and template_enabled(pair[1])",
      "lock-only render touches only lock/login templates")
    local session = assert(U.read(S.ROOT .. "/lib/signal/session.lua"))
    H.contains(session, "signal-de-file-picker",
      "session installs file picker command link")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Wireless settings controls mirror Bluetooth radio and scan buttons"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  local net_start = assert(gui:find("local function build_network", 1, true))
  local bt_start = assert(gui:find("local function build_bluetooth", 1, true))
  local net = gui:sub(net_start, bt_start - 1)
  H.contains(net, 'styled_button(wifi_st.enabled and "Turn Off" or "Turn On"',
    "wireless page has Wi-Fi power toggle")
  H.contains(net, 'styled_button("Scan"', "wireless page has Scan button")
  H.contains(net, "N.rescan_async()", "Scan triggers Wi-Fi rescan")
  H.contains(net, "N.set_wifi(want)", "Wi-Fi power toggle changes radio")
  H.contains(net, 'require("signal.quick").clear_airplane()',
    "Wi-Fi power toggle clears temporary airplane override")
  H.contains(net, 'row("Controls", controls)', "wireless controls grouped like Bluetooth")
  local account_start = assert(gui:find("local function account_summary", 1, true))
  local bt = gui:sub(bt_start, account_start - 1)
  H.contains(bt, 'styled_button(st.powered and "Turn Off" or "Turn On"',
    "Bluetooth page has radio toggle")
  H.contains(bt, 'styled_button("Scan"', "Bluetooth page has Scan")
  H.not_contains(bt, 'styled_button("Refresh"',
    "Bluetooth page relies on polling rather than a Refresh button")
end

tests["Settings sidebar follows the configured section order"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  local block = assert(gui:match("local SIDEBAR = {(.-)\n}"))
  local ids = {}
  for id in block:gmatch('id = "([%w_]+)"') do ids[#ids + 1] = id end
  H.eq(table.concat(ids, ","),
    "about,accounts,datetime,appearance,behavior,display,network,bluetooth,applications,notifications",
    "sidebar order matches About, Account, Date & time, Appearance, Behavior, Display, Network, Bluetooth, Applications, Notifications")
end

tests["Settings Behavior and Appearance pages own the moved sections"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  local behavior_start = assert(gui:find("local function build_behavior", 1, true))
  local preview_start = assert(gui:find("local function preview_row", behavior_start, true))
  local behavior = gui:sub(behavior_start, preview_start - 1)
  H.contains(behavior, 'card(box, "Focus")', "Focus moved to Behavior")
  H.contains(behavior, 'card(box, "Lockscreen")', "Lockscreen automation card renamed Lockscreen")
  H.contains(behavior, 'card(box, "Display")', "Power display section moved to Behavior")
  H.contains(behavior, 'card(box, "Suspend")', "Power suspend section moved to Behavior")
  H.not_contains(behavior, '"Automation"', "Automation card renamed")
  H.contains(behavior, 'timeout_picker_row("Lock after", "lock_timeout"',
    "lockscreen lock timeout stays wired")
  H.contains(behavior, 'timeout_picker_row("Dim after", "dim_timeout"',
    "power dim timeout stays wired")

  local appearance_start = assert(gui:find("local function build_appearance", 1, true))
  local appearance = gui:sub(appearance_start, behavior_start - 1)
  H.contains(appearance, 'local wallpaper_card = card(box, "Wallpaper")',
    "Appearance has a single top Wallpaper section")
  H.contains(appearance, "Your wallpaper drives Signal's overall appearance. All you need to do is select your inspiration",
    "Wallpaper section explains how the wallpaper drives appearance")
  H.not_contains(appearance, "still make more tweaks",
    "Wallpaper section omits the extra tweaks sentence")
  H.contains(appearance, 'styled_button("Select"',
    "Wallpaper section has one Select button")
  H.contains(appearance, 'local order = { wallpaper_card, theme_card }',
    "Wallpaper section is first on Appearance")
  H.not_contains(appearance, 'local login_card = card(box, "Lockscreen")',
    "separate Lockscreen wallpaper section removed")
  H.not_contains(appearance, 'local desktop_card = card(box, "Wallpaper")',
    "old wallpaper preview/scaling card removed")
  H.contains(appearance, 'append_window_visuals(box)',
    "window visuals are included in Appearance")
  H.contains(appearance, 'local theme_card = card(box, "Colors")\n  theme_card:pack_start(Components.option_row("Mode", {',
    "Mode lives under Colors")
  H.not_contains(appearance, 'card(box, "Appearance")',
    "redundant Appearance section removed")
  H.not_contains(appearance, 'mode_card', "no standalone Mode card remains")
  H.contains(appearance, 'opacity_group = subsection(theme_card, "Opacity")',
    "Opacity moved under Colors")
  H.contains(appearance, 'row("Active", make_scale("win_opacity", "Active"))',
    "Active window opacity lives under Colors")
  H.not_contains(appearance, 'local icon_card = card(box, "Icons")',
    "Icons section removed (always palette-generated Signal variants)")
  H.contains(appearance, 'order[#order + 1] = fonts\n  order[#order + 1] = style_card',
    "Fonts moved above Style")
  H.contains(appearance, 'local wallpaper_thumb = make_wallpaper_preview_widget(raw, state.applied_theme or t)',
    "Wallpaper section shows cached thumbnail previews in the label column")
  H.contains(appearance, 'wallpaper_row:pack_start(wallpaper_thumb, false, false, 0)',
    "Wallpaper thumbnails occupy the label column width")
  H.contains(appearance, 'wallpaper_row:pack_start(wallpaper_text, true, true, 0)',
    "Wallpaper explanation and Select align in the control column")
  H.contains(gui, "local function make_wallpaper_preview_widget(raw, theme)",
    "Settings defines the label-width wallpaper preview widget")
  H.contains(gui, "WP.thumbnail_settings(raw, theme, width)",
    "Wallpaper preview uses cached settings thumbnails")
  H.contains(gui, "local function wallpaper_signature(raw)",
    "Settings tracks committed wallpaper state for preview refresh")
  local visuals_start = assert(gui:find("local function append_window_visuals", 1, true))
  local visuals = gui:sub(visuals_start, appearance_start - 1)
  H.contains(visuals, 'card(box, "Shadows")', "Shadows moved to Appearance")
  H.contains(visuals, 'card(box, "Animations")', "Animations moved to Appearance")
  H.not_contains(visuals, 'card(box, "Opacity")',
    "Opacity is no longer a separate window card")
  H.not_contains(gui, "local function build_windows",
    "empty Windows page removed")
  H.not_contains(gui, "local function build_power",
    "empty Power page removed")
  H.not_contains(gui, "local function build_lockscreen",
    "empty Lockscreen page removed")
  H.contains(gui, 'windows = "appearance"', "legacy Windows page maps to Appearance")
  H.contains(gui, 'lockscreen = "appearance"', "legacy Lockscreen page maps to Appearance")
  H.contains(gui, 'power = "behavior"', "legacy Power page maps to Behavior")
end

tests["Network connection grouping classifies wireless, ethernet and internal interfaces"] = function()
  local N = require("signal.network")
  local function check(typ, id, label, order)
    local got_id, got_label, got_order = N.connection_group({ type_name = typ })
    H.eq(got_id, id, typ .. " group id")
    H.eq(got_label, label, typ .. " group label")
    H.eq(got_order, order, typ .. " group order")
  end
  check("802-11-wireless", "wireless", "Wireless devices", 2)
  check("bluetooth", "wireless", "Wireless devices", 2)
  check("802-3-ethernet", "ethernet", "Ethernet devices", 3)
  check("bridge", "internal", "Internal interfaces", 1)
  check("bond", "internal", "Internal interfaces", 1)
  check("vlan", "internal", "Internal interfaces", 1)
  check("wireguard", "internal", "Internal interfaces", 1)
  H.ok(1 < 2 and 2 < 3, "internal interfaces precede wireless and ethernet devices")
end

tests["Settings pages and dropdowns reuse shared UI components"] = function()
  local comp = assert(U.read(S.ROOT .. "/lib/settings/components.lua"))
  for _, fn in ipairs({
    "card", "subsection", "subsubsection", "row", "info_row", "entry",
    "entry_row", "option_group", "option_row", "toggle_switch", "toggle_row",
    "searchable_picker", "setting_row", "stepper", "action_card",
    "selector_card", "toggle_card", "conditional", "accordion_item",
    "action_buttons",
  }) do
    H.contains(comp, "function M." .. fn, "components module exports " .. fn)
  end
  H.contains(comp, "local function row_spacing(m)",
    "components centralize the label-to-control row gap")
  H.contains(comp, "spacing = row_spacing(m)",
    "shared rows separate labels and controls by twice the theme spacing")
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, "row_spacing = math.floor(sp * 2 + 0.5)",
    "Settings metrics expose twice-spacing row gap")
  H.contains(gui, "orientation = Gtk.Orientation.HORIZONTAL, spacing = wm.row_spacing",
    "Wallpaper thumbnails use twice-spacing gap to the text column")
  H.contains(gui, 'local Components = require("settings.components")',
    "Settings gui uses the shared component module")
  for _, call in ipairs({
    'Components.option_row(', 'Components.entry_row(', 'Components.conditional(',
    'Components.accordion_item(', 'Components.action_card(',
    'Components.action_buttons(', 'Components.selector_card(',
    'Components.toggle_card(', 'subsubsection(',
  }) do
    H.contains(gui, call, "Settings gui migrates to " .. call)
  end
  for _, adhoc in ipairs({
    ':add_class("sig-conn")', ':add_class("sig-startup")',
    ':add_class("wp-card")', ':add_class("sig-pill")',
  }) do
    H.not_contains(gui, adhoc, "Settings gui has no ad-hoc component " .. adhoc)
  end
  local net_start = assert(gui:find("local function build_network", 1, true))
  local bt_start = assert(gui:find("local function build_bluetooth", 1, true))
  local net = gui:sub(net_start, bt_start - 1)
  H.contains(net, "N.connection_group(conn)", "Network page groups saved connections")
  H.contains(net, "Components.accordion_item(", "Network page expands details inline")
  H.contains(net, "expanded = selected", "Network page expands only the selected connection")
  local account_start = assert(gui:find("local function account_summary", 1, true))
  local bt = gui:sub(bt_start, account_start - 1)
  H.contains(bt, "Components.accordion_item(", "Bluetooth page expands details inline")
  H.contains(bt, "expanded = selected", "Bluetooth page expands only the selected device")

  local uikit = assert(U.read(S.ROOT .. "/lib/signal/uikit.lua"))
  for _, fn in ipairs({ "toggle_size", "draw_toggle", "draw_option_entry" }) do
    H.contains(uikit, "function M." .. fn, "uikit exports " .. fn)
  end
  local function surface(path)
    return assert(U.read(S.ROOT .. path))
  end
  for _, path in ipairs({
    "/lib/wifi/gui.lua", "/lib/bluetooth/gui.lua", "/lib/quick/gui.lua",
    "/lib/media/gui.lua", "/lib/power/gui.lua",
    "/lib/notification_actions/gui.lua",
  }) do
    H.contains(surface(path), "UIKit.draw_option_entry",
      path .. " uses the shared option row renderer")
  end
  for _, path in ipairs({
    "/lib/wifi/gui.lua", "/lib/bluetooth/gui.lua", "/lib/quick/gui.lua",
  }) do
    local src = surface(path)
    H.contains(src, "UIKit.toggle_size", path .. " uses the shared toggle size")
    H.contains(src, "UIKit.draw_toggle", path .. " uses the shared toggle renderer")
  end
end

tests["Notifications settings page exposes calendar, battery and disk controls"] = function()
  local defaults = assert(U.read(S.THEME_DEFAULT))
  for _, key in ipairs({
    "notifications_calendar=on", "notifications_calendar_lead=15",
    "notifications_battery=on", "notifications_battery_threshold=20",
    "notifications_battery_full=on",
    "notifications_filesystem=on", "notifications_filesystem_threshold=90",
    "notifications_filesystem_inode_threshold=90",
    "notifications_memory=on", "notifications_memory_threshold=90",
    "notifications_thermal=on", "notifications_thermal_threshold=90",
    "notifications_updates=on", "notifications_reboot=on",
    "notifications_build=on",
  }) do
    H.contains(defaults, key, "theme default includes " .. key)
  end
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, '{ id = "notifications", label = "Notifications" }',
    "Settings sidebar has Notifications")
  H.contains(gui, "local function build_notifications",
    "Settings builds Notifications page")
  H.contains(gui, "if Battery.available() then",
    "battery controls hidden when no battery exists")
  H.contains(gui, '#NotificationCore.thermal_sensors() > 0',
    "temperature controls hidden when no sensors exist")
  H.contains(gui, '"High memory"', "memory controls present")
  H.contains(gui, '"Inodes at"', "inode threshold is part of disk card")
  H.contains(gui, '"Updates available"', "update controls present")
  H.contains(gui, '"Build out of date"', "build drift control present")
  H.contains(gui, '"Restart required"', "restart controls present")
  H.not_contains(defaults, "notifications_dnd",
    "DND remains a session-only quick toggle")
  H.contains(gui, 'build_notifications(state.content_box)',
    "Notifications page is routed")
  local autostart = assert(U.read(S.ROOT .. "/config/niri/autostart.kdl"))
  H.contains(autostart, "signal-de-notifications", "notification daemon autostarts")
  H.contains(autostart, "pgrep -f 'signal-de-display-watch$'",
    "display-watch guard anchors the pattern so pgrep never self-matches the shell")
  -- Regression: INVOCATION_ID is set for niri launched via niri-session too,
  -- so it made autostart spawn a second Waybar alongside waybar.service.
  local active_lines = {}
  for line in autostart:gmatch("[^\n]+") do
    if not line:match("^%s*//") then active_lines[#active_lines + 1] = line end
  end
  local active = table.concat(active_lines, "\n")
  H.not_contains(active, "INVOCATION_ID",
    "autostart must not use INVOCATION_ID to detect manual sessions")
  H.contains(active, "SIGNAL_DE_NIRI_SESSION",
    "autostart skips systemd-managed units via the session marker")
  H.contains(active, '[ -n \\"$SIGNAL_DE_NIRI_SESSION\\" ] ||',
    "systemd-owned units are only spawned without the session marker")
  local Build = require("signal.build")
  local session_text = Build.niri_resource_text("niri-session",
    "if hash systemctl >/dev/null 2>&1; then\n    # Import the login manager environment.\n    systemctl --user import-environment\n    systemctl --user --wait start niri.service\nfi\n")
  H.contains(session_text, "systemctl --user set-environment SIGNAL_DE_NIRI_SESSION=1",
    "niri-session sets the session marker for niri autostart")
  H.contains(session_text, "niri-sde", "niri-session is rewritten for niri-sde")
  H.contains(session_text, 'systemctl --user import-environment >> "$HOME/.cache/signal-de/logs/niri-session.log" 2>&1',
    "niri-session captures import-environment output in the session log")
  H.contains(Build.niri_resource_text("niri-session", session_text),
    "systemctl --user set-environment SIGNAL_DE_NIRI_SESSION=1",
    "session marker transform is idempotent")
  H.not_contains(Build.niri_resource_text("niri.service", "ExecStart=niri --session\n"),
    "SIGNAL_DE_NIRI_SESSION", "marker only goes into the session script")
  local service_text = Build.niri_resource_text("niri.service",
    "[Service]\nType=notify\nExecStart=niri --session\n")
  H.contains(service_text, "ExecStart=/usr/local/bin/niri-sde --session",
    "niri.service pins the absolute compositor path so PATH cannot pick a stale binary")
end

tests["theme render rejects an invalid generated Niri config"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local stub = tmp .. "/niri-stub"
    write_stub(stub, table.concat({
      "local log = os.getenv('SIGNAL_TEST_STUB_OUT')",
      "if log then local f = io.open(log, 'a'); f:write(table.concat(arg, ' ') .. '\\n'); f:close() end",
      "if arg[1] == 'validate' then",
      "  io.stderr:write('unexpected node `ignore-client-resize`\\n')",
      "  os.exit(1)",
      "end",
      "os.exit(0)",
    }, "\n") .. "\n")
    local marker = tmp .. "/niri-calls"
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local T = require("signal.theme")
      local D = require("signal.deps")
      require("signal.config_layout")
      local stub = os.getenv("TEST_NIRI_STUB")
      D.NIRI_BIN = stub
      -- Render into an isolated config tree: re-require modules after env.
      local logs = {}
      local ok, err = pcall(T.render, { log = function(line) logs[#logs + 1] = line end })
      print("RESULT", tostring(ok), tostring(err))
      print("LOG", table.concat(logs, " | "))
      local cache = io.popen("find " .. U.shell_quote(S.CACHE .. "/wallpapers") ..
        " -name 'theme-cache-*' -type d 2>/dev/null"):read("*a") or ""
      local count = select(2, cache:gsub("theme%-cache%-", ""))
      print("CACHE", tostring(count))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 30 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "TEST_NIRI_STUB=" .. stub,
        "SIGNAL_TEST_STUB_OUT=" .. marker,
      }, 35)
    if not ok then error("render validation test failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\tfalse", "invalid Niri config fails theme render")
    H.contains(out, "niri validate failed", "failed validation is reported")
    H.contains(out, "failed validation", "render error names validation")
    H.contains(assert(U.read(marker) or ""), "validate",
      "niri validate was actually invoked")
    H.contains(out, "CACHE\t0", "failed render does not leave a theme cache")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Waybar dropdown section titles use foreground labels, not accents"] = function()
  local cases = {
    { "lib/wifi/gui.lua", { "L.title", "L.net_label" } },
    { "lib/bluetooth/gui.lua", { "L.title", "L.dev_label" } },
    { "lib/media/gui.lua", { "L.now", "L.output", "L.volume" } },
    { "lib/power/gui.lua", { "L.title" } },
    { "lib/calendar/gui.lua", { "L.title", "L.upcoming", "L.mail_label" } },
    { "lib/quick/gui.lua", { "L.title" } },
    { "lib/battery/gui.lua", { "L.title" } },
  }
  for _, case in ipairs(cases) do
    local text = assert(U.read(S.ROOT .. "/" .. case[1]), "read " .. case[1])
    for _, key in ipairs(case[2]) do
      local found = nil
      for line in text:gmatch("[^\n]+") do
        if line:find(key .. ".layout", 1, true) and line:find("draw_text", 1, true) then
          found = line
          break
        end
      end
      H.ok(found ~= nil, case[1] .. " draws " .. key)
      H.contains(found, "t.fg", case[1] .. " " .. key .. " uses foreground")
      H.not_contains(found, "t.accent", case[1] .. " " .. key .. " avoids accent")
    end
  end
  local overview = assert(U.read(S.ROOT .. "/lib/overview/gui.lua"))
  local header_line = nil
  for line in overview:gmatch("[^\n]+") do
    if line:find("el.title_layout", 1, true) and line:find("draw_text", 1, true) then
      header_line = line
      break
    end
  end
  H.ok(header_line ~= nil, "overview draws group header")
  H.contains(header_line, "t.fg", "launcher group header uses foreground")
  H.not_contains(header_line, "t.accent", "launcher group header avoids accent")
end

tests["quick settings session overrides and waybar module are wired"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local stub_dir = tmp .. "/stub"
    U.mkdir(stub_dir)
    local log_path = tmp .. "/quick.log"
    local wifi_state = tmp .. "/wifi.state"
    local bt_state = tmp .. "/bt.state"
    local dnd_state = tmp .. "/dnd.state"
    assert(U.write(wifi_state, "on\n"))
    assert(U.write(bt_state, "on\n"))
    local function stub(name, body)
      local path = stub_dir .. "/" .. name
      write_stub(path, body)
    end
    stub("nmcli", table.concat({
      "local f = assert(io.open(os.getenv('QUICK_TEST_LOG'), 'a'))",
      "f:write('nmcli ' .. table.concat(arg, ' ') .. '\\n'); f:close()",
      "local cmd = table.concat(arg, ' ')",
      "local sf = os.getenv('QUICK_TEST_WIFI_STATE')",
      "local function set(v) local h = assert(io.open(sf, 'w')); h:write(v .. '\\n'); h:close() end",
      "if cmd:find('radio wifi off', 1, true) then set('off'); os.exit(0) end",
      "if cmd:find('radio wifi on', 1, true) then set('on'); os.exit(0) end",
      "if cmd:find('-f WIFI,WIFI-HW radio', 1, true) then",
      "  local h = assert(io.open(sf, 'r')); local v = h:read('*l'); h:close()",
      "  io.stdout:write((v == 'on' and 'enabled' or 'disabled') .. ':enabled\\n')",
      "end",
      "os.exit(0)",
    }, "\n") .. "\n")
    stub("bluetoothctl", table.concat({
      "local f = assert(io.open(os.getenv('QUICK_TEST_LOG'), 'a'))",
      "f:write('bluetoothctl ' .. table.concat(arg, ' ') .. '\\n'); f:close()",
      "local cmd = table.concat(arg, ' ')",
      "local sf = os.getenv('QUICK_TEST_BT_STATE')",
      "local function set(v) local h = assert(io.open(sf, 'w')); h:write(v .. '\\n'); h:close() end",
      "if cmd:find('power off', 1, true) then set('off'); print('Changing power off succeeded'); os.exit(0) end",
      "if cmd:find('power on', 1, true) then set('on'); print('Changing power on succeeded'); os.exit(0) end",
      "if cmd:find('show', 1, true) then",
      "  local h = assert(io.open(sf, 'r')); local v = h:read('*l'); h:close()",
      "  print('Controller 00:11:22:33:44:55 (public)')",
      "  print('Alias: testhost')",
      "  print('Powered: ' .. (v == 'on' and 'yes' or 'no'))",
      "  os.exit(0)",
      "end",
      "os.exit(0)",
    }, "\n") .. "\n")
    stub("makoctl", table.concat({
      "local df = os.getenv('QUICK_TEST_DND_STATE')",
      "local function read() local h = io.open(df, 'r'); if not h then return '' end local v = h:read('*l') or ''; h:close(); return v end",
      "local function write(v) local h = assert(io.open(df, 'w')); h:write(v); h:close() end",
      "local cmd = table.concat(arg, ' ')",
      "if cmd == 'mode' then",
      "  print('default')",
      "  if read() == 'on' then print('do-not-disturb') end",
      "  os.exit(0)",
      "elseif cmd == 'mode -a do-not-disturb' then write('on')",
      "elseif cmd == 'mode -r do-not-disturb' then write('off')",
      "elseif cmd == 'list' then",
      "  print('Notification 1: First')",
      "  print('  App name: test')",
      "  print('')",
      "  print('Notification 2: Second')",
      "  print('  App name: test')",
      "end",
      "os.exit(0)",
    }, "\n") .. "\n")
    stub("systemctl", "os.exit(1)\n")
    stub("pgrep", "os.exit(1)\n")
    stub("udevadm", "print('E: ID_INPUT_TOUCHPAD=1')\nos.exit(0)\n")
    local swayidle = tmp .. "/swayidle-stub"
    write_stub(swayidle, "os.exit(0)\n")

    local code = [[
      local Quick = require("signal.quick")
      local Idle = require("signal.idle")
      local T = require("signal.theme")
      local U = require("signal.util")
      local N = require("signal.network")
      local B = require("signal.bluetooth")
      local raw = T.load_raw()
      print("DEFAULTS", raw.screen_off_timeout, raw.dim_timeout, raw.lock_fade_ms)
      local _, idle_ok = Quick.set_keep_awake(true)
      local keep_args = table.concat(Idle.args(raw), " ")
      print("KEEP", tostring(Quick.keep_awake()),
        tostring(keep_args:find("timeout", 1, true) ~= nil))
      Quick.set_keep_awake(false)
      local awake_args = table.concat(Idle.args(raw), " ")
      print("AWAKE", tostring(Quick.keep_awake()),
        tostring(awake_args:find("timeout", 1, true) ~= nil))
      local ok_a, err_a = Quick.set_airplane(true)
      print("AIRPLANE_ON", tostring(ok_a), tostring(err_a), tostring(Quick.airplane()))
      local ok_b, err_b = Quick.set_airplane(false)
      print("AIRPLANE_OFF", tostring(ok_b), tostring(err_b), tostring(Quick.airplane()))
      print("RESTORED", tostring(N.status().enabled), tostring(B.status().powered))
      print("DND_AVAILABLE", tostring(Quick.dnd_available()))
      local ok_d = Quick.set_dnd(true)
      print("DND_ON", tostring(ok_d), tostring(Quick.dnd_enabled()))
      Quick.set_dnd(false)
      print("DND_OFF", tostring(Quick.dnd_enabled()))
      print("COUNT", tostring(Quick.notification_count()))
      print("DISMISS", tostring(Quick.dismiss_all_notifications()))
      local Touchpad = require("signal.touchpad")
      print("TOUCHPAD_AVAILABLE", tostring(Touchpad.available()))
      local ok_t1 = Quick.set_touchpad_disabled(true)
      print("TOUCHPAD_ON", tostring(ok_t1), tostring(Quick.touchpad_disabled()),
        tostring(Touchpad.target_path()), tostring(U.is_link(Touchpad.link_path())))
      local ok_t2 = Quick.set_touchpad_disabled(false)
      print("TOUCHPAD_OFF", tostring(ok_t2), tostring(Quick.touchpad_disabled()),
        tostring(U.exists(Touchpad.target_path())), tostring(U.is_link(Touchpad.link_path())))
      Quick.save({ keep_awake = true })
      local path = Quick.state_path()
      local text = assert(U.read(path))
      U.write(path, text:gsub('"session":"[^"]*"', '"session":"old-session"'))
      print("RESET", tostring(Quick.keep_awake()))
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "PATH=" .. stub_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      "QUICK_TEST_LOG=" .. log_path,
      "QUICK_TEST_WIFI_STATE=" .. wifi_state,
      "QUICK_TEST_BT_STATE=" .. bt_state,
      "QUICK_TEST_DND_STATE=" .. dnd_state,
      "SIGNAL_SWAYIDLE_BIN=" .. swayidle,
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { log = "/dev/null" })
    if not ok then error("quick settings test failed:\n" .. tostring(out), 0) end
    H.contains(out, "DEFAULTS\t600\t0\t2000", "idle display defaults")
    H.contains(out, "KEEP\ttrue\tfalse", "keep awake disables idle timers")
    H.contains(out, "AWAKE\tfalse\ttrue", "timers return when keep awake is off")
    H.contains(out, "AIRPLANE_ON\ttrue", "airplane mode toggles on")
    H.contains(out, "AIRPLANE_OFF\ttrue", "airplane mode toggles off")
    H.contains(out, "RESTORED\ttrue\ttrue", "airplane mode restores radios")
    H.contains(out, "DND_AVAILABLE\ttrue", "makoctl detected")
    H.contains(out, "DND_ON\ttrue\ttrue", "do-not-disturb enables")
    H.contains(out, "DND_OFF\tfalse", "do-not-disturb disables")
    H.contains(out, "COUNT\t2", "notification count parses makoctl list")
    H.contains(out, "DISMISS\ttrue", "dismiss all runs makoctl")
    H.contains(out, "TOUCHPAD_AVAILABLE\ttrue", "touchpad detection")
    H.contains(out, "TOUCHPAD_ON\ttrue\ttrue", "touchpad disable writes runtime include")
    H.contains(out, "TOUCHPAD_OFF\ttrue\tfalse\tfalse\tfalse",
      "touchpad enable removes runtime override")
    H.contains(out, "RESET\tfalse", "session token resets overrides")
    local calls = U.read(log_path) or ""
    H.contains(calls, "nmcli radio wifi off", "airplane disables Wi-Fi")
    H.contains(calls, "nmcli radio wifi on", "airplane restores Wi-Fi")
    H.contains(calls, "bluetoothctl power off", "airplane disables Bluetooth")
    H.contains(calls, "bluetoothctl power on", "airplane restores Bluetooth")

    local wb = assert(U.read(S.ROOT .. "/config/waybar/config.jsonc.tmpl"))
    H.contains(wb, '"custom/quick"', "Waybar quick module registered")
    H.contains(wb, "signal-de-quick", "Waybar quick click handler")
    H.contains(wb, "\\ueb9b", "Waybar quick rocket icon")
    H.contains(wb, '"custom/battery"', "Waybar battery module registered")
    H.contains(wb, "signal-de-waybar-battery", "Waybar battery emitter")
    local style = assert(U.read(S.ROOT .. "/config/waybar/style.css.tmpl"))
    H.contains(style, "#custom-quick", "Waybar quick styles present")
    H.contains(style, "#custom-battery", "Waybar battery styles present")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["waybar network segment shows a friendly wired label, not the interface name"] = function()
  local wb = assert(U.read(S.ROOT .. "/config/waybar/config.jsonc.tmpl"))
  H.contains(wb, "format-ethernet", "network module has an ethernet format")
  H.contains(wb, "Wired", "ethernet segment shows a friendly label")
  H.not_contains(wb, "{ifname}", "raw interface name placeholder removed")
end

tests["network dropdown finds the active ethernet connection and its IPv4 details"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local stub_dir = tmp .. "/stub-bin"
    U.mkdir(stub_dir)
    write_stub(stub_dir .. "/nmcli", table.concat({
      "local cmd = table.concat(arg, ' ')",
      "if cmd:find('connection show uuid', 1, true) then",
      "  io.stdout:write('GENERAL.STATE:activated\\nconnection.id:Wired connection 1\\nconnection.type:802-3-ethernet\\nconnection.interface-name:enx9c69d39fa080\\nipv4.method:auto\\nIP4.ADDRESS[1]:192.168.1.23/24\\nIP4.GATEWAY:192.168.1.1\\nIP4.DNS[1]:1.1.1.1\\n')",
      "  os.exit(0)",
      "end",
      "if cmd:find('connection show', 1, true) then",
      "  io.stdout:write('Wired connection 1:abc123:802-3-ethernet:enx9c69d39fa080:yes:yes\\nHome Wi-Fi:def456:802-11-wireless:wlan0:no:yes\\n')",
      "  os.exit(0)",
      "end",
      "os.exit(0)",
    }, "\n") .. "\n")
    local code = [[
      local N = require("signal.network")
      local w = N.active_ethernet()
      print("WIRED", w and w.name or "nil", w and w.device or "",
        w and w.ipv4_addresses or "", w and w.ipv4_gateway or "",
        w and w.ipv4_dns or "")
    ]]
    local env = env_prefix(tmp, {
      "LUA_PATH=" .. lua_path(),
      "PATH=" .. stub_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
    })
    local ok, _, out = U.run(env .. " timeout 20 lua5.4 -e " .. U.shell_quote(code),
      { log = "/dev/null" })
    if not ok then error("active ethernet test failed:\n" .. tostring(out), 0) end
    H.contains(out,
      "WIRED\tWired connection 1\tenx9c69d39fa080\t192.168.1.23/24\t192.168.1.1\t1.1.1.1",
      "active ethernet name, device and IPv4 details")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["lock launch path uses resolved binary without locking the live session"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local gtklock = tmp .. "/gtklock-stub"
    local shimdir = tmp .. "/shim"
    local src = tmp .. "/wallpaper.png"
    write_stub(gtklock, stub_body("gtklock"))
    write_stub(shimdir .. "/pgrep", "os.exit(1)\n")
    U.run("convert -size 32x18 xc:'#224466' " .. U.shell_quote(src),
      { log = "/dev/null" })
    local code = [[
      local U = require("signal.util")
      local T = require("signal.theme")
      local Lock = require("signal.lock")
      local src = os.getenv("TEST_WALLPAPER")
      T.set_many({ wallpaper = src, theme_mode = "manual", appearance = "dark" })
      local ok = Lock.run(function(line) io.stdout:write(line, "\n") end,
        { no_fade = true, wait = false })
      print("RESULT", tostring(ok))
      os.exit(ok and 0 or 1)
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "PATH=" .. shimdir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
        "SIGNAL_GTKLOCK_BIN=" .. gtklock,
        "SIGNAL_TEST_STUB_OUT=" .. marker,
        "TEST_WALLPAPER=" .. src,
      }, 15)
    if not ok then error("lock launch path failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\ttrue", "lock run returned true")
    for _ = 1, 40 do
      if U.exists(marker) then break end
      os.execute("sleep 0.05")
    end
    local recorded = U.read(marker)
    H.ok(recorded ~= nil, "stub gtklock must be launched")
    H.contains(recorded, "--layout", "launched layout arg")
    H.contains(recorded, "--style", "launched style arg")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["lock launch prepares composed background before starting animation"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local gtklock = tmp .. "/gtklock-stub"
    local shimdir = tmp .. "/shim"
    local src = tmp .. "/wallpaper.png"
    write_stub(gtklock, stub_body("gtklock"))
    write_stub(shimdir .. "/pgrep", "os.exit(1)\n")
    U.run("convert -size 32x18 xc:'#224466' " .. U.shell_quote(src),
      { log = "/dev/null" })
    local code = [[
      local U = require("signal.util")
      local T = require("signal.theme")
      local LoginBg = require("signal.login_bg")
      local Lock = require("signal.lock")
      local src = os.getenv("TEST_WALLPAPER")
      assert(src and U.exists(src), "wallpaper fixture")
      local raw = T.load_raw()
      raw.wallpaper = src
      raw.theme_mode = "manual"
      raw.appearance = "dark"
      T.set_many({ wallpaper = src, theme_mode = "manual", appearance = "dark" })
      local expected = assert(LoginBg.prepare(raw, function(line)
        io.stdout:write("LOG ", line, "\n")
      end), "composed background")
      os.remove(expected)
      local ok = Lock.run(function(line) io.stdout:write(line, "\n") end,
        { no_fade = true, wait = false })
      print("RESULT", tostring(ok), tostring(expected), U.exists(expected))
      os.exit(ok and 0 or 1)
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "PATH=" .. shimdir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
        "SIGNAL_GTKLOCK_BIN=" .. gtklock,
        "SIGNAL_TEST_STUB_OUT=" .. marker,
        "TEST_WALLPAPER=" .. src,
      }, 15)
    if not ok then error("lock background prep failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\ttrue\t", "lock run returned true")
    H.contains(out, "\ttrue", "composed background exists at launch")
    for _ = 1, 40 do
      if U.exists(marker) then break end
      os.execute("sleep 0.05")
    end
    local recorded = assert(U.read(marker), "stub gtklock must be launched")
    H.contains(recorded, "--background", "launched background arg")
    H.contains(recorded, "login-", "launched login wallpaper")
    H.contains(recorded, "-raw-", "launched raw wallpaper (no pre-scaling)")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["lock refuses gtklock when the composed background cannot be made"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local gtklock = tmp .. "/gtklock-stub"
    local shimdir = tmp .. "/shim"
    write_stub(gtklock, stub_body("gtklock"))
    write_stub(shimdir .. "/pgrep", "os.exit(1)\n")
    local code = [[
      local T = require("signal.theme")
      local Lock = require("signal.lock")
      local LoginBg = require("signal.login_bg")
      T.set_many({ wallpaper = "/missing/wallpaper.jpg", theme_mode = "manual" })
      LoginBg.prepare = function() return nil end
      local ok = Lock.run(function(line) io.stdout:write(line, "\n") end,
        { no_fade = true, wait = false })
      print("RESULT", tostring(ok))
      os.exit(0)
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "PATH=" .. shimdir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
        "SIGNAL_GTKLOCK_BIN=" .. gtklock,
        "SIGNAL_TEST_STUB_OUT=" .. marker,
      }, 15)
    if not ok then error("lock refusal path failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\tfalse", "lock run refuses to launch without assets")
    H.contains(out, "lock background unavailable before launch",
      "asset preparation failure is logged")
    os.execute("sleep 0.2")
    H.ok(not U.exists(marker), "gtklock must not launch without background")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["installed manifest removes managed config and preserves overlays unless purged"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local managed = tmp .. "/.config/waybar/signal-de/config.jsonc"
    local user = tmp .. "/.config/waybar/config.jsonc"
    U.mkdir(managed:match("^(.*)/[^/]+$"))
    assert(U.write(managed, "managed\n"))
    assert(U.write(user, "user\n"))
    local manifest_path = tmp .. "/.config/signal-de/installed.json"
    U.mkdir(tmp .. "/.config/signal-de")
    local function write_manifest()
      local manifest = {
        version = 1,
        components = {
          config = {
            kind = "config",
            name = "Signal user configs",
            version = "test",
            files = { managed },
            dirs = {},
            user_files = { user },
            user_dirs = {},
          },
        },
      }
      assert(U.write(manifest_path, Json.encode(manifest) .. "\n"))
    end
    local function uninstall(purge)
      local code = [[
        local Installed = require("signal.installed")
        local ok, removed = Installed.uninstall(function(line)
          io.stdout:write(tostring(line), "\n")
        end, { purge = os.getenv("TEST_PURGE") == "1" })
        print("RESULT", tostring(ok), tostring(removed))
        os.exit(ok and 0 or 1)
      ]]
      return run_isolated(tmp, "timeout 10 lua5.4 -e " .. U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "TEST_PURGE=" .. (purge and "1" or "0"),
      }, 15)
    end
    write_manifest()
    local ok1, _, out1 = uninstall(false)
    if not ok1 then error("manifest uninstall failed:\n" .. tostring(out1), 0) end
    H.ok(not U.exists(managed), "managed config file removed")
    H.ok(U.exists(user), "user overlay preserved without --purge")
    H.ok(not U.exists(manifest_path), "manifest removed")
    write_manifest()
    local ok2, _, out2 = uninstall(true)
    if not ok2 then error("purge uninstall failed:\n" .. tostring(out2), 0) end
    H.ok(not U.exists(managed), "managed config removed with purge")
    H.ok(not U.exists(user), "user overlay removed with purge")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["launcher cache builds icon aliases separately from theme icon generation"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local base = tmp .. "/.local/share/icons/Signal-Candy-Dark"
    local scalable = base .. "/apps/scalable"
    U.mkdir(scalable)
    assert(U.write(base .. "/index.theme", table.concat({
      "[Icon Theme]",
      "Name=Signal-Candy-Dark",
      "Directories=apps/scalable",
      "",
      "[apps/scalable]",
      "Size=48",
      "Type=Scalable",
      "",
    }, "\n")))
    for _, name in ipairs({ "accessories-text-editor", "applications-utilities" }) do
      assert(U.write(scalable .. "/" .. name .. ".svg",
        '<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48"></svg>\n'))
    end
    U.mkdir(tmp .. "/.local/share/applications")
    assert(U.write(tmp .. "/.local/share/applications/my-editor.desktop", table.concat({
      "[Desktop Entry]",
      "Type=Application",
      "Name=My Editor",
      "Exec=my-editor",
      "Icon=my-custom-editor",
      "Categories=TextEditor;",
      "",
    }, "\n")))
    local code = [[
      local Apps = require("signal.apps")
      local U = require("signal.util")
      Apps.visible_entries()
      local aliases = require("signal.icon_aliases").load()
      print("ALIAS", tostring(aliases and aliases.aliases["my-custom-editor"]))
      local IDyn = require("signal.icon_theme_dynamic")
      local t = {
        appearance = "dark", bg = "#000000", surface = "#111111",
        surface_alt = "#222222", fg = "#ffffff", muted = "#888888",
        border = "#333333", accent = "#ff0000", accent_fg = "#000000",
        urgent = "#aa0000", ansi1 = "#aa0000", ansi2 = "#00aa00",
        ansi3 = "#aaaa00", ansi4 = "#0000aa", ansi5 = "#aa00aa",
        ansi6 = "#00aaaa",
      }
      local pal = IDyn.palette_from_theme(t)
      local dir = IDyn.generate("dark", pal)
      print("CACHE_HAS_ALIAS",
        tostring(U.exists(dir .. "/apps/scalable/my-custom-editor.svg")))
      IDyn.ensure_active(t)
      print("INSTALLED_HAS_ALIAS", tostring(U.is_link(
        os.getenv("HOME") .. "/.local/share/icons/Signal-Dynamic-Dark/apps/scalable/my-custom-editor.svg")))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { "LUA_PATH=" .. lua_path() }, 25)
    if not ok then
      error("icon alias cache test failed:\n" .. tostring(out), 0)
    end
    H.contains(out, "ALIAS\taccessories-text-editor", "custom app icon alias")
    H.contains(out, "CACHE_HAS_ALIAS\tfalse",
      "recoloured icon cache must not bake aliases")
    H.contains(out, "INSTALLED_HAS_ALIAS\ttrue",
      "installed theme applies cached aliases")
    H.ok(U.exists(tmp .. "/.local/share/icons/Signal-Dynamic-Dark/apps/scalable/my-custom-editor.svg"),
      "installed alias symlink exists")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["tray icon variants are fixed single-color assets with fallbacks"] = function()
  local Build = require("signal.icon_theme_build")
  local sample = table.concat({
    '<?xml version="1.0"?>',
    '<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">',
    '<defs><filter id="signal-edge" x="-8%" y="-8%" width="116%" height="116%">',
    '<feMorphology operator="erode" radius="0.24"/></filter></defs>',
    '<g filter="url(#signal-edge)">',
    '<path d="M4 4H44V44H4Z" fill="#112233" stroke="#445566" stroke-width="1.2"/>',
    '<rect x="10" y="10" width="8" height="8" style="fill:rgb(10,20,30);stroke:none"/>',
    '<path d="M20 20H28" fill="none" stroke="white" stroke-width="1.2"/>',
    '</g></svg>',
  }, "\n")
  local dark = Build.tray_svg(sample, "dark")
  local light = Build.tray_svg(sample, "light")
  H.eq(Build.TRAY_COLORS.dark, "#e8e4e3", "dark tray glyph is light")
  H.eq(Build.TRAY_COLORS.light, "#161210", "light tray glyph is dark")
  H.not_contains(dark, "#112233", "tray dark flattens source fill colors")
  H.not_contains(dark, "#445566", "tray dark flattens source stroke colors")
  H.not_contains(dark, "rgb(", "tray dark flattens rgb colors")
  H.not_contains(dark, "signal-edge", "tray dark drops the thinning filter")
  H.not_contains(dark, "white", "named colors are flattened too")
  H.contains(dark, 'style="fill:#e8e4e3;stroke:none"', "tray dark keeps none")
  H.not_contains(dark, 'fill="#e8e4e3" stroke="#e8e4e3"',
    "filled glyphs drop the adaptive expansion stroke")
  H.contains(dark, 'fill="none" stroke="#e8e4e3" stroke-width="1.38"',
    "outline strokes stay slightly heavier than the base weight")
  H.contains(light, "#161210", "light tray variant uses the dark glyph color")
  H.not_contains(light, "#e8e4e3", "light tray variant has no light glyph color")

  local TrayIcons = require("signal.tray_icons")
  H.eq(TrayIcons.resolve_appearance({ appearance = "light" }, ""), "light",
    "explicit light appearance selects light tray glyphs")
  H.eq(TrayIcons.resolve_appearance({ appearance = "auto" },
    "name=auto\nappearance=light\n"), "light",
    "auto appearance resolves from the wallpaper cache")
  H.eq(TrayIcons.resolve_appearance({ appearance = "auto" },
    "name=auto\nappearance=dark\n"), "dark",
    "dark auto appearance selects light glyphs")
  H.eq(TrayIcons.resolve_appearance({}, ""), "dark",
    "missing auto cache falls back to dark")

  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local icons = tmp .. "/.local/share/icons"
    local function write_theme(name, color)
      for _, rel in ipairs({ "apps/scalable", "mimetypes/scalable" }) do
        U.mkdir(icons .. "/" .. name .. "/" .. rel)
      end
      assert(U.write(icons .. "/" .. name .. "/index.theme",
        "[Icon Theme]\nName=" .. name .. "\nDirectories=apps/scalable,mimetypes/scalable\n"))
      for _, pair in ipairs({
        { "apps/scalable/multimedia-audio-player.svg", color },
        { "apps/scalable/applications-utilities.svg", color },
        { "mimetypes/scalable/application-x-executable.svg", color },
      }) do
        assert(U.write(icons .. "/" .. name .. "/" .. pair[1],
          '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">' ..
          '<path fill="' .. pair[2] .. '" d="M0 0H16V16H0Z"/></svg>\n'))
      end
    end
    write_theme("Signal-Tray-Dark", "#e8e4e3")
    write_theme("Signal-Tray-Light", "#161210")
    U.mkdir(icons .. "/Signal-Candy-Dark/apps/scalable")
    assert(U.write(icons .. "/Signal-Candy-Dark/index.theme",
      "[Icon Theme]\nName=Signal-Candy-Dark\nDirectories=apps/scalable\n"))
    assert(U.write(icons .. "/Signal-Candy-Dark/apps/scalable/multimedia-audio-player.svg",
      '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">' ..
      '<path fill="#e0786f" d="M0 0H16V16H0Z"/></svg>\n'))
    local code = [[
      local U = require("signal.util")
      local TI = require("signal.tray_icons")
      local IDyn = require("signal.icon_theme_dynamic")
      local dark = assert(TI.resolve({ icon = "multimedia-audio-player" }, "dark"))
      local light = assert(TI.resolve({ icon = "multimedia-audio-player" }, "light"))
      print("DIRECT", dark, light)
      local alias = assert(TI.resolve({ icon = "io.bassi.Amberol" }, "dark"))
      print("ALIAS", alias)
      local semantic = assert(TI.resolve({
        id = "unknown-music.desktop", name = "Unknown Music",
        icon = "unknown-music", categories = { Music = true },
      }, "dark"))
      print("SEMANTIC", semantic)
      local generic = assert(TI.resolve({
        id = "zzz.desktop", name = "Zzz", icon = "zzz", categories = {},
      }, "light"))
      print("GENERIC", generic)
      local t = {
        appearance = "dark", bg = "#000000", surface = "#111111",
        surface_alt = "#222222", fg = "#ffffff", muted = "#888888",
        border = "#333333", accent = "#ff0000", accent_fg = "#000000",
        urgent = "#aa0000", ansi1 = "#aa0000", ansi2 = "#00aa00",
        ansi3 = "#aaaa00", ansi4 = "#0000aa", ansi5 = "#aa00aa",
        ansi6 = "#00aaaa",
      }
      local pal = IDyn.palette_from_theme(t)
      local dir = assert(IDyn.generate("dark", pal))
      local tray_path = os.getenv("HOME") ..
        "/.local/share/icons/Signal-Tray-Dark/apps/scalable/multimedia-audio-player.svg"
      local tray_text = U.read(tray_path) or ""
      print("TRAY_OK", tostring(tray_text:find("#e8e4e3", 1, true) ~= nil))
      local dyn_text = U.read(dir .. "/apps/scalable/multimedia-audio-player.svg") or ""
      print("DYNAMIC_OK", tostring(dyn_text:find("#e0786f", 1, true) == nil and
        dyn_text:find("#ff0000", 1, true) ~= nil))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 20 lua5.4 -e " ..
      U.shell_quote(code), { "LUA_PATH=" .. lua_path() }, 25)
    if not ok then
      error("tray icon variant test failed:\n" .. tostring(out), 0)
    end
    local dark_dir = tmp .. "/.local/share/icons/Signal-Tray-Dark/"
    local light_dir = tmp .. "/.local/share/icons/Signal-Tray-Light/"
    H.contains(out, "DIRECT\t" .. dark_dir .. "apps/scalable/multimedia-audio-player.svg\t" ..
      light_dir .. "apps/scalable/multimedia-audio-player.svg",
      "direct icon names resolve in the appearance-specific tray theme")
    H.contains(out, "ALIAS\t" .. dark_dir .. "apps/scalable/multimedia-audio-player.svg",
      "missing app icon names use semantic aliases")
    H.contains(out, "SEMANTIC\t" .. dark_dir .. "apps/scalable/multimedia-audio-player.svg",
      "semantic category fallback resolves missing tray icons")
    H.ok(out:find("GENERIC\t" .. light_dir ..
      "mimetypes/scalable/application-x-executable.svg", 1, true) or
      out:find("GENERIC\t" .. light_dir ..
      "apps/scalable/applications-utilities.svg", 1, true),
      "unmatched app icons fall back to a generic executable icon")
    H.contains(out, "TRAY_OK\ttrue",
      "palette icon generation never recolors fixed tray assets")
    H.contains(out, "DYNAMIC_OK\ttrue",
      "dynamic palette icons are still generated separately")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["sudo cleanup only removes passfiles owned or explicitly passed"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local runtime = tmp .. "/.runtime"
    local path = runtime .. "/signal-de-sudo-password"
    U.mkdir(runtime)
    assert(U.write(path, "secret\n"))
    local code = [[
      local Sudo = require("signal.sudo")
      local U = require("signal.util")
      local path = os.getenv("TEST_PASSFILE")
      local before = U.exists(path)
      Sudo.cleanup()
      local after_unowned = U.exists(path)
      local created = Sudo.write_password("pw")
      Sudo.cleanup()
      local after_owned = U.exists(created)
      assert(U.write(path, "again\n"))
      Sudo.cleanup(path)
      local after_explicit = U.exists(path)
      print("RESULT", tostring(before), tostring(after_unowned),
        tostring(after_owned), tostring(after_explicit))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "TEST_PASSFILE=" .. path,
      }, 15)
    if not ok then error("sudo cleanup test failed:\n" .. tostring(out), 0) end
    H.contains(out, "RESULT\ttrue\ttrue\tfalse\tfalse",
      "unowned passfile kept; owned/explicit passfiles removed")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["pinned source build reuse requires matching ref, patch, binary and no rebuild"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local Rec = require("signal.recommended_apps")
    local repo = tmp .. "/repo"
    init_repo(repo)
    commit_file(repo, "file.txt", "v1\n", "v1")
    git("tag v1", repo)
    local binary = tmp .. "/app-binary"
    assert(U.write(binary, "stub\n"))
    local app = {
      name = "Test App", git_ref = "v1", cargo_bin = "app-binary",
      binary = binary,
    }
    H.eq(Rec.source_build_can_reuse(app, repo, {}), true, "matching ref reuses build")
    H.eq(Rec.source_build_can_reuse(app, repo, { rebuild = true }), false,
      "--rebuild forces build")
    -- Add a patch and apply its changes in the working tree; the build stamp
    -- must also match the patch contents before reusing the binary.
    assert(U.write(repo .. "/file.txt", "v2\n"))
    local diff_text = git("diff", repo)
    local patch_file = tmp .. "/app.patch"
    assert(U.write(patch_file, diff_text))
    app.patch = patch_file
    H.eq(Rec.source_build_can_reuse(app, repo, {}), false,
      "missing patch build stamp forces build")
    local sha = Rec.source_patch_sha(app)
    assert(U.write(repo .. "/.signal-de-patch.sha256", sha .. "\n"))
    H.eq(Rec.source_build_can_reuse(app, repo, {}), true,
      "matching ref and patch stamp reuse build")
    assert(U.write(patch_file, diff_text .. "\n# changed patch\n"))
    H.eq(Rec.source_build_can_reuse(app, repo, {}), false,
      "changed patch forces rebuild")
    os.remove(binary)
    H.eq(Rec.source_build_can_reuse(app, repo, {}), false,
      "missing binary forces build")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["source clone pins a raw commit SHA that is not the default branch tip"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local Rec = require("signal.recommended_apps")
    local remote = tmp .. "/remote.git"
    local work = tmp .. "/work"
    git("init -q --bare " .. U.shell_quote(remote))
    init_repo(work)
    commit_file(work, "README.md", "one\n", "one")
    git("remote add origin " .. U.shell_quote(remote), work)
    git("push -q -u origin main", work)
    git("symbolic-ref HEAD refs/heads/main", remote)
    local sha = U.trim(git("rev-parse HEAD", work))
    H.ok(#sha == 40, "expected a full commit SHA: " .. tostring(sha))
    commit_file(work, "two.txt", "two\n", "two")
    git("push -q origin main", work)

    local src = tmp .. "/clone"
    local ok, out = Rec.clone_source({ git_url = remote, git_ref = sha }, src)
    H.eq(ok, true, "raw SHA clone succeeds: " .. tostring(out))
    H.eq(U.trim(git("rev-parse HEAD", src)), sha,
      "clone checks out the pinned commit, not the default branch tip")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["source clone still pins a tag through the branch path"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local Rec = require("signal.recommended_apps")
    local remote = tmp .. "/remote.git"
    local work = tmp .. "/work"
    git("init -q --bare " .. U.shell_quote(remote))
    init_repo(work)
    commit_file(work, "README.md", "one\n", "one")
    git("tag v1", work)
    git("remote add origin " .. U.shell_quote(remote), work)
    git("push -q -u origin main", work)
    git("push -q origin v1", work)
    git("symbolic-ref HEAD refs/heads/main", remote)
    local sha = U.trim(git("rev-parse v1", work))
    commit_file(work, "two.txt", "two\n", "two")
    git("push -q origin main", work)

    local src = tmp .. "/clone-tag"
    local ok, out = Rec.clone_source({ git_url = remote, git_ref = "v1" }, src)
    H.eq(ok, true, "tag clone succeeds: " .. tostring(out))
    H.eq(U.trim(git("rev-parse HEAD", src)), sha,
      "tag clone checks out the tagged commit")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["login access discovery finds human users, homes and primary groups"] = function()
  local Access = require("signal.login_access")
  local passwd = table.concat({
    "matt:x:1000:1000:Matt:/home/matt:/bin/bash",
    "alice:x:1001:1001:Alice:/home/alice:/bin/bash",
    "bob:x:1002:1001:Bob:/home/bob:/bin/bash",
    "root:x:0:0:root:/root:/bin/bash",
    "daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin",
    "shared:x:1003:100:Shared:/home/shared:/bin/bash",
    "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin",
  }, "\n")
  local group_txt = table.concat({
    "matt:x:1000:", "alice:x:1001:", "users:x:100:", "nogroup:x:65534:",
  }, "\n")
  local users = Access.human_users_from(passwd, group_txt)
  H.eq(#users, 3, "human users only (root, daemon, shared-gid and nobody excluded)")
  H.eq(users[1].name, "matt", "first user")
  H.eq(users[1].home, "/home/matt", "home parsed")
  H.eq(users[1].group, "matt", "primary group resolved")
  H.eq(users[3].name, "bob", "shared primary group still lists each user")
  H.eq(users[3].group, "alice", "bob shares alice's primary group")
  H.eq(Access.greeter_groups_from("_greetd video input render matt")["matt"], true,
    "id -Gn output parses into a set")
  H.eq(Access.needs_grant(nil), true, "absent ACL entry needs the grant")
  H.eq(Access.needs_grant("--x"), false, "x entry is already sufficient")
  H.eq(Access.needs_grant("r-x"), false, "broader entry carrying x is left alone")
  H.eq(Access.needs_grant("rw-"), true, "entry without x still needs traverse")
  H.eq(Access.needs_grant("---"), true,
    "mask-clobbered entry (effective ---) needs a re-grant")
end

tests["logout dry-run and stubbed quit path avoid a real logout"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local niri = tmp .. "/.local/bin/niri-sde"
    write_stub(niri, stub_body("niri"))
    local extra = {
      "LUA_PATH=" .. lua_path(),
      "SIGNAL_TEST_STUB_OUT=" .. marker,
    }

    local ok_dry, _, out_dry = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-logout") .. " --dry-run",
      extra, 20)
    if not ok_dry then error("logout dry-run failed:\n" .. tostring(out_dry), 0) end
    H.contains(out_dry, "fade to black:", "logout fade plan")
    H.contains(out_dry, "msg action quit --skip-confirmation", "logout quit command")
    H.ok(not U.exists(marker), "dry-run must not invoke compositor")

    local code = [[
      local Logout = require("signal.logout")
      local ok = Logout.perform(function(line) io.stdout:write(line, "\n") end)
      print("RESULT", tostring(ok))
      os.exit(ok and 0 or 1)
    ]]
    local ok_perform, _, out_perform = run_isolated(tmp,
      "timeout 10 lua5.4 -e " .. U.shell_quote(code), extra, 15)
    if not ok_perform then
      error("logout perform path failed:\n" .. tostring(out_perform), 0)
    end
    H.contains(out_perform, "RESULT\ttrue", "logout perform returned true")
    local recorded = U.read(marker)
    H.ok(recorded ~= nil, "stub niri must be invoked")
    H.contains(recorded, "niri msg action quit --skip-confirmation",
      "compositor quit args")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["explicit lock and logout use the uniform fade; fade setting only affects idle fades"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local niri = tmp .. "/.local/bin/niri-sde"
    local gtklock = tmp .. "/gtklock-stub"
    write_stub(niri, stub_body("niri"))
    write_stub(gtklock, stub_body("gtklock"))
    -- Isolate host session state: without these, the live session being
    -- locked (gtklock/LockedHint) would short-circuit Lock.run.
    local stub_bin = tmp .. "/stubbin"
    U.mkdir(stub_bin)
    write_stub(stub_bin .. "/pgrep", "os.exit(1)\n")
    write_stub(stub_bin .. "/loginctl", "print('no')\nos.exit(0)\n")
    local extra = {
      "LUA_PATH=" .. lua_path(),
      "SIGNAL_TEST_STUB_OUT=" .. marker,
      "SIGNAL_GTKLOCK_BIN=" .. gtklock,
      "NIRI_SOCKET=test-socket",
      "PATH=" .. stub_bin .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      "XDG_SESSION_ID=signal-de-test-session",
    }
    local conf_dir = tmp .. "/.config/signal-de"
    U.mkdir(conf_dir)
    local default_conf = assert(U.read(S.ROOT .. "/theme/theme.conf.default"))
    local wallpaper = tmp .. "/wallpaper.png"
    U.run("magick -size 16x9 xc:blue " .. U.shell_quote(wallpaper) ..
      " 2>/dev/null || convert -size 16x9 xc:blue " .. U.shell_quote(wallpaper), { log = "/dev/null" })
    H.ok(U.exists(wallpaper), "test wallpaper generated")
    assert(U.write(conf_dir .. "/theme.conf",
      default_conf:gsub("lock_fade_ms=2000", "lock_fade_ms=3000")
        :gsub("wallpaper=[^\n]*", "wallpaper=" .. wallpaper)))

    local ok_lock, _, out_lock = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-lock") .. " --dry-run",
      extra, 20)
    if not ok_lock then error("explicit lock dry-run failed:\n" .. tostring(out_lock), 0) end
    H.contains(out_lock, "signal-lock-fade --duration-ms 500",
      "explicit lock uses the uniform 500ms fade, not the fade setting")

    local ok_idle, _, out_idle = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-lock") .. " --dry-run --idle",
      extra, 20)
    if not ok_idle then error("idle lock dry-run failed:\n" .. tostring(out_idle), 0) end
    H.contains(out_idle, "signal-idle-lock-fade --duration-ms 3000",
      "idle lock fade still uses the fade setting")

    local ok_logout, _, out_logout = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-logout") .. " --dry-run",
      extra, 20)
    if not ok_logout then error("logout dry-run failed:\n" .. tostring(out_logout), 0) end
    H.contains(out_logout, "fade to black: 500 ms",
      "explicit logout uses the uniform 500ms fade, not the fade setting")

    local code = [[
      local Fade = require("signal.fade")
      local Lock = require("signal.lock")
      local Logout = require("signal.logout")
      local stderr = io.stderr
      local quiet = function() end
      local lock_bin, lock_lib = Lock.resolve_bin()

      local info = select(2, Lock.run(quiet, { wait = true, timeout = 1 }))

      print("LOCK_MS", tostring(info and info.fade_ms))
      Logout.perform(quiet, {})
      print("STANDARD_MS", tostring(Fade.standard_ms()))
      os.exit(0)
    ]]
    local ok_run, _, out_run = run_isolated(tmp,
      "timeout 15 lua5.4 -e " .. U.shell_quote(code), extra, 20)
    if not ok_run then error("lock/logout fade run failed:\n" .. tostring(out_run), 0) end
    H.contains(out_run, "LOCK_MS\t500", "live explicit lock fade duration is 500ms")
    H.contains(out_run, "STANDARD_MS\t500", "standard fade duration is 500ms")
    local recorded = U.read(marker) or ""
    H.contains(recorded, "signal-lock-fade --duration-ms 500",
      "explicit lock invokes compositor fade at 500ms")
    H.contains(recorded, "signal-fade-to-black --duration-ms 500",
      "explicit logout invokes compositor fade at 500ms")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["lock fade holds black until the lock surface draws"] = function()
  local lock = assert(U.read(S.ROOT .. "/lib/signal/lock.lua"))
  H.contains(lock, "Fade.reveal_lock_fade(log)",
    "explicit lock reveals only after confirming the session locked")
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "do_lock_fade(renderer, duration, false, None)",
    "manual lock fade holds black instead of auto-revealing")
end

tests["power menu masks every monitor and closes on any backdrop click"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/power/gui.lua"))
  H.contains(gui, "get_n_monitors", "power backdrop enumerates monitors")
  H.contains(gui, "on_button_press_event = function()",
    "power backdrop closes on a click outside the menu")
  H.contains(gui, "Fade.blur_mask_in()", "power menu triggers the central blur mask")
  H.contains(gui, "Fade.blur_mask_out()", "power menu fades the central blur mask out")
  H.contains(gui, "local function start_mask_after_paint()",
    "power menu can defer the mask until the panel is painted")
  H.contains(gui, "schedule_mask_after_paint()\n    return ok",
    "power mask starts after the panel's first frame")
  H.not_contains(gui, "Fade.blur_mask_in()\n  UIKit.present(surface",
    "power mask no longer starts before the main panel maps")
  H.not_contains(gui, "set_source_rgba(scrim", "power menu no longer paints its own scrim")
  H.contains(gui, "monitor = UIKit.primary_monitor()",
    "power menu renders on the primary output")
  H.contains(gui, "Fade.OVERLAY_FADE_MS + 60",
    "power keeps its surface mapped through the mask fade-out")
  H.not_contains(gui, "paint_with_alpha(fade_alpha",
    "power panel opacity is driven by the compositor mask timeline")
end

tests["Settings wallpaper thumbnails use a cached label-width overlap layout"] = function()
  local WP = require("signal.wallpapers")
  local geo = WP.settings_thumb_layout(156, 1920, 1080)
  H.eq(geo.full_w, 156, "full thumbnail matches the label column width")
  H.eq(geo.full_h, 88, "single desktop thumbnail keeps the screen aspect ratio")
  H.eq(geo.each_w + geo.offset_x, 156,
    "combined pair takes only the label column width")
  H.eq(geo.each_w, 104, "pair thumbnail width (50% horizontal overlap, larger cards)")
  H.eq(geo.each_h, 59, "pair thumbnail height (16:9-ish screen aspect)")
  H.eq(geo.offset_x, 52, "horizontal offset for 50% overlap")
  H.eq(geo.offset_y, 30, "vertical offset for 50% overlap")
  H.ok(geo.each_w > 89, "50% overlap makes the pair thumbnails larger")
  local h_overlap = (geo.each_w - (geo.full_w - geo.each_w)) / geo.each_w
  local v_overlap = (geo.each_h - geo.offset_y) / geo.each_h
  H.ok(h_overlap > 0.45 and h_overlap < 0.55, "horizontal overlap is about 50%")
  H.ok(v_overlap > 0.45 and v_overlap < 0.55, "vertical overlap is about 50%")
  local gui_src = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  local preview_start = assert(gui_src:find("local function make_wallpaper_preview_widget", 1, true))
  local preview_end = assert(gui_src:find("local function build_appearance", preview_start, true))
  local preview_widget = gui_src:sub(preview_start, preview_end - 1)
  H.not_contains(preview_widget, "cr:stroke()",
    "Settings wallpaper preview thumbnails draw no borders")
  local wp = assert(U.read(S.ROOT .. "/lib/signal/wallpapers.lua"))
  H.contains(wp, "function M.settings_thumb_plan(raw, theme, width, screen_w, screen_h)",
    "settings thumbnail plan computes desktop/lockscreen cache paths")
  H.contains(wp, 'add("lockscreen", lock_path, lock_mode,',
    "lockscreen thumbnail is the lower layer")
  H.contains(wp, 'add("desktop", desktop_path, desktop_mode, 0, 0, geo.each_w, geo.each_h)',
    "desktop thumbnail is drawn on top of lockscreen")
  H.contains(wp, 'add("desktop", desktop_path, desktop_mode, 0, 0, geo.full_w, geo.full_h)',
    "Use Desktop shows a full label-width desktop thumbnail")
  H.contains(wp, "M.thumbnail_card(src, geo.full_w, geo.full_h, mode, bg, sw)",
    "wallpaper preparation prewarms label-width preview thumbnails")
  local wall_cli = assert(U.read(S.ROOT .. "/lib/cli/wallpaper.lua"))
  H.contains(wall_cli, "thumbnail_settings(ttheme, ttheme)",
    "wallpaper preview worker prewarms settings thumbnails")
  local cli = assert(U.read(S.ROOT .. "/lib/cli/wallpaper_selector.lua"))
  H.contains(cli, "WP.thumbnail_settings(T.load_raw(), T.load())",
    "wallpaper selector prewarms/refreshes settings thumbnails on apply")
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, "local fresh = T.load_raw_committed()",
    "Settings refreshes thumbnails when external wallpaper selection changes")
end

tests["wallpaper selector and dropdowns stay on the primary output"] = function()
  local sel = assert(U.read(S.ROOT .. "/lib/wallpaper_selector/gui.lua"))
  H.contains(sel, "monitor = UIKit.primary_monitor()",
    "wallpaper selector maps onto the primary output")
  local uikit = assert(U.read(S.ROOT .. "/lib/signal/uikit.lua"))
  H.contains(uikit, "function M.primary_monitor()", "uikit resolves the primary Gdk monitor")
  H.contains(uikit, "get_model", "primary monitor matches Niri's configured output model")
end

tests["wallpaper browser click focuses without scrolling, prompt tiles update, focus labels"] = function()
  local browser = assert(U.read(S.ROOT .. "/lib/settings/wallpaper_browser.lua"))
  H.contains(browser, "Clicking moves keyboard focus to the clicked cell without scrolling",
    "browser click comment documents focus without scroll")
  H.contains(browser, "if clicked_index then focus = clicked_index end",
    "clicking a thumbnail moves focus to that thumbnail")
  H.not_contains(browser, "area:grab_focus()\n    for _, rect in ipairs(hit_cells)",
    "browser click does not focus the area before resolving the cell")
  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, '{ label = "Click", value = "click" }', "focus mode uses Click label")
  H.contains(gui, '{ label = "Follow", value = "follow" }', "focus mode uses Follow label")
  H.contains(gui, "local current_id = current", "prompt grid tracks selected preview")
  H.contains(gui, "state.pending_changes.prompt_style",
    "prompt border reflects the pending selection before apply")
  H.contains(gui, "local committed_prompt_style = detected or \"custom\"",
    "prompt selection compares against the committed style")
  H.contains(gui, "if val == committed_prompt_style then",
    "re-selecting the committed prompt undoes the pending change")
  H.contains(gui, 'change_setting("prompt_style", { prompt_style = target })',
    "prompt changes go through the central change_setting path")
  H.contains(gui, 'prompt_style = { keys = { "prompt_style" }, apply = COMMON_THEME }',
    "prompt change descriptor stays pending without rebuilding the page")
  H.contains(gui, 'styled_button("Reset", { "sig-action" }, reset_pending)',
    "footer has a Reset button next to Apply")
  H.contains(gui, "local function reset_pending()", "Reset restores the window snapshot")
  H.contains(gui, "state.original_conf_text = U.read(T.conf_path())",
    "Settings captures the original config text for Reset")
  H.contains(gui, "state.reset_button",
    "footer reset button follows the pending-change count")
end

tests["lock and greeter confine pointer and keep focus on the primary screen"] = function()
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "pub fn pointer_confine_output", "Niri confines pointer for lock/greeter")
  H.contains(patch, "is_greeter_session", "Niri detects the greeter session")
  H.contains(patch, "SIGNAL_DE_GREETER", "greeter session sets the env marker")
  H.contains(patch, "pub fn confine_pointer", "pointer motion clamps to the confined output")
  H.contains(patch, "lock_surface_focus", "lock focus resolves the primary lock surface")
  H.contains(patch, "move_cursor_to_output(&primary)", "locking moves the pointer to primary")
  local tmpl = assert(U.read(S.ROOT .. "/config/greetd/niri.kdl.tmpl"))
  H.contains(tmpl, "focus-ring {\n        off\n    }", "greeter compositor disables focus ring")
  H.contains(tmpl, "open-fullscreen true", "greeter window is forced fullscreen")
  H.contains(tmpl, 'match app-id=r#"^apps\\.regreet$"#', "greeter window rule matches ReGreet")
  local lm = assert(U.read(S.ROOT .. "/lib/signal/login_manager.lua"))
  H.contains(lm, "env SIGNAL_DE_GREETER=1", "greetd runs Niri with the greeter marker")
  H.contains(lm, "exec >/var/log/regreet/greeter.log 2>&1",
    "greeter compositor output is logged instead of printed to the VT")
  H.contains(lm, "/var/lib/regreet/greeter.niri.kdl",
    "greeter compositor uses the resolved per-user Niri config")
  H.contains(lm, "install_repo_file(live_niri, \"/etc/greetd/niri.kdl\")",
    "etc greetd niri symlinks to the resolved live config")
  local ga = assert(U.read(S.ROOT .. "/lib/cli/greeter_apply.lua"))
  H.contains(ga, 'dir:match("^(.*)/greetd$")',
    "greeter apply keeps the user's login icon data dir reachable")
end

tests["reboot and shutdown share a compositor fade from power and launcher"] = function()
  local PA = require("signal.power_action")
  H.contains(PA.command("reboot", "systemctl"), "--no-block reboot",
    "reboot uses a non-blocking systemd request")
  H.contains(PA.command("shutdown", "systemctl"), "--no-block poweroff",
    "shutdown uses a non-blocking systemd request")
  local power = assert(U.read(S.ROOT .. "/lib/power/gui.lua"))
  H.contains(power, 'PowerAction.run(action.id',
    "power menu uses the shared fade then system power action")
  H.not_contains(power, 'U.shell_quote(systemctl) .. " reboot"',
    "power menu no longer invokes reboot without the fade")
  local overview = assert(U.read(S.ROOT .. "/lib/cli/overview.lua"))
  H.contains(overview, 'PowerAction.run("reboot"',
    "launcher reboot uses the shared fade")
  H.contains(overview, 'PowerAction.run("shutdown"',
    "launcher shutdown uses the shared fade")
  H.not_contains(overview, 'run_command("systemctl reboot")',
    "launcher no longer invokes reboot without the fade")
  local src = assert(U.read(S.ROOT .. "/lib/signal/power_action.lua"))
  H.contains(src, "Fade.fade_to_black", "system power fades every monitor to black")
  H.contains(src, "Fade.clear", "failed system power clears the held fade")

  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local marker = tmp .. "/stub.out"
    local niri = tmp .. "/.local/bin/niri-sde"
    local systemctl = tmp .. "/systemctl-stub"
    write_stub(niri, stub_body("niri"))
    write_stub(systemctl, stub_body("systemctl"))
    local code = [[
      local PA = require("signal.power_action")
      local logs = {}
      local function log(line) logs[#logs + 1] = line end
      local ok = PA.run("reboot", log, {
        systemctl = os.getenv("TEST_SYSTEMCTL"), settle_ms = 10,
      })
      print("OK", tostring(ok))
      print("LOGS", table.concat(logs, " | "))
      os.exit(ok and 0 or 1)
    ]]
    local ok_run, _, out_run = run_isolated(tmp,
      "timeout 10 lua5.4 -e " .. U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "SIGNAL_TEST_STUB_OUT=" .. marker,
        "TEST_SYSTEMCTL=" .. systemctl,
        "NIRI_SOCKET=test-socket",
      }, 15)
    if not ok_run then error("power action fade test failed:\n" .. tostring(out_run), 0) end
    H.contains(out_run, "OK\ttrue", "power action succeeds with stubs")
    H.contains(out_run, "fade to black: 500 ms", "power action requests the fade")
    local recorded = U.read(marker) or ""
    local fade_pos = recorded:find("signal-fade-to-black --duration-ms 500", 1, true)
    local sys_pos = recorded:find("systemctl --no-block reboot", 1, true)
    H.ok(fade_pos ~= nil, "power action invokes the compositor fade first")
    H.ok(sys_pos ~= nil and fade_pos < sys_pos,
      "system power command runs after the fade finishes")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["blur mask locks keyboard focus to the overlay above it"] = function()
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "let blur_mask_focus = if self.niri.blur_mask_blocks_input()",
    "keyboard focus prefers the exclusive overlay above the mask")
  H.contains(patch, "mapped.place_within_backdrop() || !mapped.fades_with_blur_mask()",
    "mask focus only picks the overlay apps above it")
  H.contains(patch, "window focus under\n+        // the pointer must not change while the mask is up",
    "focus-follows-mouse is suspended while the mask blocks input")
  H.contains(patch, "if !self.niri.blur_mask_blocks_input() {\n+                    self.niri.layout.focus_output(&output);",
    "clicking another monitor does not steal active output under the mask")
end

tests["login fade reveals every output together only after all have presented"] = function()
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "pub theme_reveal_pending: bool", "Niri tracks a global reveal gate")
  H.contains(patch, "pub theme_reveal_seen: HashSet<Output>", "Niri tracks presented outputs")
  H.contains(patch, "fn start_global_theme_reveal", "Niri starts all reveals from one clock time")
  H.contains(patch, "fade.start_reveal_at(now)", "all outputs share one reveal start")
  H.contains(patch, "holding new output {} black until all outputs are ready",
    "outputs connecting during the reveal stay black")
  local ft = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(ft, "start_reveal_at", "FadeTiming supports a shared reveal timestamp")
end

tests["waybar tooltips anchor to monitor-local bottom center"] = function()
  local c = assert(U.read(S.ROOT .. "/config/waybar/center-tooltip.c"))
  H.not_contains(c, "gdk_window_get_origin(parent_window", "tooltip does not rely on Wayland parent origin")
  H.contains(c, "sw / 2", "tooltip anchors at the horizontal center")
  H.contains(c, "sh - margin", "tooltip anchors at the bottom margin")
end

tests["generated light/dark palettes and Manuscript roles meet contrast targets"] = function()
  local Auto = require("signal.autotheme")
  local MT = require("signal.manuscript_theme")
  local U = require("signal.util")
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    for _, hex in ipairs({ "#ffe066", "#ff9e5e", "#9be7ff", "#e8d8a0" }) do
      local img = tmp .. "/" .. hex:gsub("#", "") .. ".png"
      assert(U.run("convert -size 32x18 xc:'" .. hex .. "' " .. U.shell_quote(img)),
        "create contrast fixture")
      for _, appearance in ipairs({ "light", "dark" }) do
        local pal = assert(Auto.derive(img, appearance))
        for _, row in ipairs(Auto.audit(pal)) do
          H.ok(row.ok, row.label .. " " .. tostring(row.ratio) .. " >= " .. tostring(row.required))
        end
        local roles = MT.roles(pal)
        local content_bgs = {
          "bg", "surface", "surface_alt", "quote_bg", "code_bg", "table_bg",
          "inline_code_bg", "callout_note_bg", "callout_tip_bg",
          "callout_warning_bg", "callout_danger_bg", "callout_important_bg",
        }
        local text_roles = {
          "fg", "muted", "accent", "urgent", "h1", "h2", "h3", "h4", "h5",
          "h6", "link", "wikilink", "footnote",
          "ansi0", "ansi1", "ansi2", "ansi3", "ansi4", "ansi5", "ansi6",
          "ansi7", "ansi8", "ansi9", "ansi10", "ansi11", "ansi12", "ansi13",
          "ansi14", "ansi15",
        }
        for _, role in ipairs(text_roles) do
          for _, bgkey in ipairs(content_bgs) do
            H.ok(Auto.contrast(roles[role], roles[bgkey]) >= 4.5,
              appearance .. " " .. role .. "/" .. bgkey .. " contrast")
          end
        end
        local pairs_to_check = {
          { "inline_code_fg/bg", roles.inline_code_fg, roles.inline_code_bg },
          { "code_fg/bg", roles.code_fg, roles.code_bg },
          { "quote_fg/bg", roles.quote_fg, roles.quote_bg },
          { "accent_fg/accent", roles.accent_fg, roles.accent },
          { "search_match", roles.search_match_fg, roles.search_match_bg },
          { "search_current", roles.search_current_fg, roles.search_current_bg },
          { "def:error badge", roles.bg, roles.urgent },
          { "def:warning badge", roles.bg, roles.ansi3 },
          { "def:note badge", roles.bg, roles.ansi6 },
        }
        for _, pair in ipairs(pairs_to_check) do
          H.ok(Auto.contrast(pair[2], pair[3]) >= 4.5,
            appearance .. " " .. pair[1] .. " contrast")
        end
      end
    end
    local bright = Auto.accent_foreground("#ffe066", "light")
    H.ok(Auto.contrast(bright, "#ffe066") >= 4.5, "bright accents use dark button text")
    local theme = assert(U.read(S.ROOT .. "/lib/signal/theme.lua"))
    H.contains(theme, "function M.accent_foreground", "theme exposes accent contrast helper")
    local settings = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
    H.contains(settings, "updates.accent_fg = T.accent_foreground",
      "editing accent updates button text")
    H.contains(theme, "U.write(tmp, content)", "generated theme files write atomically")
    local sv_pos = assert(theme:find("render_sv(light_roles", 1, true))
    local conf_pos = assert(theme:find('local dst = output_path("config/manuscript/theme.conf"', 1, true))
    H.ok(sv_pos < conf_pos,
      "Manuscript SourceView schemes are written before the watched palette file")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Starship prompts use ANSI palette colors so terminal recolors scrollback"] = function()
  local SP = require("signal.shell_prompt")
  local t = {
    bg = "#101114", fg = "#e5e4e7", accent = "#c58cff",
    accent_fg = "#fafafa", urgent = "#ff6b81", muted = "#a6a1b0",
  }
  local ansi = {
    "#101114", "#ff6b81", "#6ddc8a", "#f2c94c", "#6ea8ff", "#c58cff", "#5fd7e0", "#d0d0d8",
    "#a6a1b0", "#ff8a9d", "#8be8a3", "#ffe07a", "#8fbcff", "#d8a8ff", "#82e8ef", "#fafafa",
  }
  for i = 0, 15 do t["ansi" .. i] = ansi[i + 1] end
  for _, style in ipairs(SP.STYLES) do
    local info = {}
    for k, v in pairs(t) do info[k] = v end
    info.prompt_style = style.id
    local vars = SP.starship_vars(info)
    for key, value in pairs(vars) do
      if key:match("_style$") then
        H.ok(not tostring(value):find("#", 1, true),
          style.id .. " " .. key .. " uses an ANSI color, not truecolor hex")
      end
    end
    local cfg = SP.render_config(info, style.id)
    H.ok(cfg ~= nil and not cfg:find("#%x%x%x%x%x%x"), "rendered prompt has no hex colors")
    H.contains(vars.starship_character_success_style, "purple",
      "accent maps to the matching ANSI color")
    H.contains(vars.starship_character_error_style, "red",
      "urgent maps to the matching ANSI color")
    H.contains(vars.starship_user_style, "bright-black",
      "muted maps to the ANSI muted slot")
  end
end

tests["blur mask overlay is central and shared by all full-screen overlays"] = function()
  local Fade = require("signal.fade")
  H.ok(type(Fade.blur_mask_in) == "function", "fade exposes blur_mask_in")
  H.ok(type(Fade.blur_mask_out) == "function", "fade exposes blur_mask_out")
  H.ok(Fade.OVERLAY_FADE_MS == 500, "overlay fade matches Niri's 500ms fade")
  local power = assert(U.read(S.ROOT .. "/lib/power/gui.lua"))
  H.contains(power, "Fade.OVERLAY_FADE_MS + 60", "power menu uses shared fade duration")
  H.not_contains(power, "Fade.ease(", "power panel opacity is compositor-driven")
  local sel = assert(U.read(S.ROOT .. "/lib/wallpaper_selector/gui.lua"))
  H.contains(sel, "Fade.blur_mask_in()", "wallpaper selector triggers the central blur mask")
  H.contains(sel, "Fade.blur_mask_out()", "wallpaper selector fades the blur mask out")
  H.contains(sel, "local function start_mask_after_paint()",
    "wallpaper selector defers its mask until the first frame is painted")
  H.contains(sel, "schedule_mask_after_paint()\n    return ok",
    "selector mask starts after its first frame")
  H.contains(sel, "Fade.OVERLAY_FADE_MS + 60",
    "wallpaper selector stays mapped through the mask fade-out")
  H.not_contains(sel, "Fade.ease(", "wallpaper panel opacity is compositor-driven")
  H.contains(sel, 'namespace = "signal-de-wallpapers-backdrop"',
    "wallpaper selector uses transparent off-primary click capturers")
  H.contains(sel, "get_n_monitors",
    "wallpaper selector enumerates monitors for off-primary backdrops")
  H.contains(sel, "primary_geo",
    "wallpaper selector skips its own primary-monitor surface")
  H.contains(sel, "keyboard = false",
    "selector off-primary backdrops do not take keyboard focus")
  H.contains(sel, "if not closing and close_keep_selection then close_keep_selection() end",
    "clicking the blur mask on another monitor closes the selector")
  H.not_contains(sel, "draw_scrim", "wallpaper selector no longer paints its own scrim")
  local rules = assert(U.read(S.ROOT .. "/config/niri/window-rules.kdl"))
  H.not_contains(rules, "background-effect", "layer rules no longer blur backdrops")
  H.not_contains(rules, "signal-de-power-backdrop", "power backdrop has no blur rule")
  H.not_contains(rules, "signal-de-wallpapers-backdrop", "selector backdrop has no blur rule")
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "pub struct BlurMask", "Niri owns a central BlurMask overlay")
  H.contains(patch, "SignalBlurMaskIn", "Niri exposes blur-mask-in action")
  H.contains(patch, "SignalBlurMaskOut", "Niri exposes blur-mask-out action")
  H.contains(patch, "fn blur_mask_blocks_input", "blur mask blocks input beneath it")
  H.contains(patch, "fn blur_mask_blocks_keyboard", "blur mask blocks keyboard focus beneath it")
  H.contains(patch, "mask.scrim.into()", "Niri draws the shared mask scrim")
  H.contains(patch, "mask.blur.into()", "Niri draws the shared mask blur")
  H.contains(patch, "fades_with_blur_mask", "Niri layers can fade with the blur mask")
  H.contains(patch, '"signal-de-power" | "signal-de-wallpapers"',
    "power menu and selector layer namespaces fade with the mask")
  H.contains(patch, "extra_alpha: f32", "layer alpha multiply shares the mask fade")
  H.not_contains(patch, "HelperBackdrop", "helper uses the shared blur mask")
end

tests["login and lock geometry share half the output height"] = function()
  local LoginBg = require("signal.login_bg")
  local geo = LoginBg.geometry(1536, 960)
  H.eq(geo.disc, 480, "disc is half the logical output height")
  H.eq(geo.clock, 58, "clock is 0.12x the disc")
  H.eq(geo.date, 16, "date is 0.28x the clock")
  local lock = assert(U.read(S.ROOT .. "/lib/signal/lock.lua"))
  H.not_contains(lock, "SIGNAL_GTKLOCK_SCALE",
    "lock no longer passes a redundant fractional scale env")
end

tests["hot-plug output changes queue instead of overwriting each other"] = function()
  local patch = assert(U.read(S.ROOT .. "/patches/niri-26.04-opacity-fade.patch"))
  H.contains(patch, "pending_output_change: Vec<OutputChange>",
    "deferred output changes queue so two rapid outputs don't drop one")
  H.contains(patch, "state.niri.pending_output_change.drain(..)",
    "the hotplug timer drains every queued output change")
end

tests["Settings window CSS rounds only the headerbar top and content bottom corners"] = function()
  local gui = assert(U.read(S.ROOT .. "/lib/settings/style.lua"))
  local window_rule = nil
  for line in gui:gmatch("[^\n]+") do
    if line:find("window.csd, window.solid-csd", 1, true) then
      window_rule = line
      break
    end
  end
  H.ok(window_rule ~= nil, "Settings has a window.csd radius rule")
  H.contains(window_rule, "border-radius: 0 0 {{corner_radius}}px {{corner_radius}}px",
    "window.csd rounds only the bottom (content) corners")
  local header_rule = nil
  for line in gui:gmatch("[^\n]+") do
    if line:find("headerbar {", 1, true) and line:find("border-radius", 1, true) then
      header_rule = line
      break
    end
  end
  H.ok(header_rule ~= nil, "Settings has a headerbar radius rule")
  H.contains(header_rule,
    "border-radius: {{corner_radius}}px {{corner_radius}}px 0 0",
    "headerbar rounds only the top (outer) corners")
end

tests["Settings keeps all edits pending until Apply and resets on close"] = function()
  local SP = require("signal.settings_pending")
  local p = SP.merge(nil, { skip_wallpaper = true })
  H.ok(p ~= nil, "first visual change creates pending reload")
  H.eq(p.restart_wallpaper, false, "non-wallpaper change does not restart wallpaper")
  H.eq(p.skip_waybar, false, "default change reloads Waybar")
  H.eq(p.skip_mako, false, "default change reloads Mako")
  H.eq(p.fade, true, "default change keeps the desktop fade")
  -- A display edit uses fade=false; combined with another visual change the
  -- final refresh still fades once.
  p = SP.merge(p, { fade = false, skip_waybar = true })
  H.eq(p.fade, true, "mixed pending changes still fade once")
  H.eq(p.skip_waybar, false, "one Waybar-visible change reloads Waybar")
  -- A display-only edit keeps its no-fade path.
  local display_only = SP.merge(nil, { fade = false, skip_waybar = true, skip_mako = true })
  H.eq(display_only.fade, false, "display-only edit skips the fade")
  H.eq(display_only.skip_waybar, true, "display-only edit skips Waybar")
  H.eq(display_only.skip_mako, true, "display-only edit skips Mako")
  -- Wallpaper always wins and skips only surfaces every queued change skipped.
  local wp = SP.merge(nil, { restart_wallpaper = true })
  wp = SP.merge(wp, { skip_waybar = true, skip_mako = true })
  H.eq(wp.restart_wallpaper, true, "wallpaper restart survives merging")
  H.eq(wp.skip_waybar, false, "wallpaper change still reloads Waybar")
  H.eq(wp.skip_mako, false, "wallpaper change still reloads Mako")
  local both_skip = SP.merge(nil, { skip_waybar = true, skip_mako = true })
  both_skip = SP.merge(both_skip, { skip_waybar = true, skip_mako = true })
  H.eq(both_skip.skip_waybar, true, "all-skipped Waybar stays skipped")
  H.eq(both_skip.skip_mako, true, "all-skipped Mako stays skipped")
  -- Specialized renderers survive coalescing only when every pending setting
  -- uses the same mode; mixing a specialized setting with a full one falls
  -- back to a full theme render. Rebuild requests survive too.
  local lock = SP.merge(nil, { render_mode = "lock", rebuild = true, fade = false,
    skip_waybar = true, skip_mako = true })
  lock = SP.merge(lock, { render_mode = "lock", rebuild = true, fade = false,
    skip_waybar = true, skip_mako = true })
  H.eq(lock.render_mode, "lock", "lock-only pending changes keep the lock renderer")
  H.eq(lock.rebuild, true, "pending rebuild requests survive merging")
  H.eq(lock.fade, false, "lock-only pending changes still skip the fade")
  local clock = SP.merge(nil, { render_mode = "clock", skip_wallpaper = true })
  clock = SP.merge(clock, { render_mode = "clock", skip_wallpaper = true })
  H.eq(clock.render_mode, "clock", "clock-only pending changes keep the clock renderer")
  local mixed = SP.merge(lock, { render_mode = "clock", skip_wallpaper = true })
  H.eq(mixed.render_mode, "full", "mixed render modes fall back to full theme render")
  H.eq(mixed.rebuild, true, "rebuild still survives mixed pending changes")

  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, "state.pending_apply = SettingsPending.merge(state.pending_apply, opts)",
    "Settings queues visual changes while the window is open")
  H.contains(gui, "local ok = apply_now(visual)",
    "Settings commits one coalesced desktop reload only from Apply")
  H.contains(gui, " [esc] cancel",
    "Settings footer tells users closing discards pending changes")
  H.contains(gui, 'styled_button("Apply", { "sig-action", "sig-primary" }, flush_pending)',
    "footer Apply button commits pending changes")
  H.ok(not gui:find("if pending then apply_now(pending) end", 1, true),
    "Settings close no longer applies pending changes")
  H.contains(gui, "T.clear_raw_override()",
    "Settings close drops the in-process draft overlay")
  H.contains(gui, 'T.set_raw_override(state.original_raw)',
    "Settings edits are isolated from the committed theme.conf until Apply")
  local scale_start = gui:find("local function format_scale", 1, true) or 1
  local scale_fmt = gui:sub(scale_start, scale_start + 240)
  H.contains(scale_fmt, 'return string.format("%.2f", tonumber(v) or 0)',
    "Settings opacity/shadow scale values keep trailing zeros to fixed precision")
  H.contains(gui, 'state.footer_label:set_text(" ")',
    "Settings footer stays present with no text when clean")
  H.ok(not gui:find("state.footer:hide()", 1, true),
    "Settings footer is never hidden")
  H.contains(gui, "footer_label:set_margin_top(wm.padding)",
    "Settings footer has single padding above the text")
  H.contains(gui, "footer_label:set_margin_bottom(wm.window_pad)",
    "Settings footer has double padding below the text")
  local menu = assert(U.read(S.ROOT .. "/lib/cli/menu.lua"))
  H.contains(menu, 'if page == "about" or page == "" then page = nil end',
    "menu Settings launch without a page lets Settings restore its last section")
  local wb = assert(U.read(S.ROOT .. "/config/waybar/config.jsonc.tmpl"))
  H.contains(wb, '"on-click": "signal-de-menu settings",',
    "Waybar settings button requests the default (remembered) Settings section")
  H.not_contains(wb, "signal-de-menu settings about",
    "Waybar settings button no longer forces the About section")
  H.contains(gui, 'S.CACHE .. "/settings-state"',
    "Settings remembers its last UI section in cache")
  H.contains(gui, "state.page = normalize_page(saved_page)",
    "Settings restores the last section when no page was requested (migrating legacy page ids)")
  H.contains(gui, "if not requested_page then",
    "explicit Settings page requests override the remembered section")
  H.contains(gui, "state.restore_scroll = saved_scroll",
    "Settings restores the previous scroll position")
  H.contains(gui, "if changed then state.restore_scroll = 0 end",
    "switching Settings sections resets scroll to the top")
  H.ok(not gui:find('T.set_many({ dim_brightness = text })\n      apply(', 1, true),
    "dim brightness edit does not trigger a visual reload")
  H.ok(not gui:find('T.set_many({ lock_before_suspend = value })\n      apply(', 1, true),
    "lock-before-suspend edit does not trigger a visual reload")
  H.ok(not gui:find('apply({ skip_wallpaper = true, skip_waybar = true, skip_mako = true, fade = false })', 1, true),
    "idle timeout/fade edits do not trigger a visual reload")
end

tests["waybar config changes restart the managed bar instead of in-place reload"] = function()
  local src = assert(U.read(S.ROOT .. "/lib/signal/reload.lua"))
  -- SIGUSR2's in-place config reload duplicates bars when the output set
  -- changes (stacking them until waybar segfaults), so the systemd-managed bar
  -- is restarted cleanly on a config change instead.
  H.contains(src, "systemctl --user restart waybar.service",
    "managed waybar is restarted cleanly on config change")
end

tests["Settings central change registry tracks, reverts, applies and resets consistently"] = function()
  local Changes = require("signal.settings_changes")
  -- Numeric formatting differences are not changes.
  H.ok(Changes.same_value("12", "12.0"), "numeric string formatting compares equal")
  H.ok(Changes.same_value("0.95", "0.950"), "decimal padding compares equal")
  H.ok(not Changes.same_value("12", "13"), "different numbers differ")
  H.ok(Changes.same_value(nil, nil), "missing keys compare equal")
  H.ok(not Changes.same_value("5", nil), "present vs missing differs")
  local sp = { keys = { "corner_radius", "spacing" } }
  H.ok(Changes.dirty(sp, { corner_radius = "6", spacing = "10" },
    { corner_radius = "5", spacing = "10" }), "any owned key differing is dirty")
  H.ok(not Changes.dirty(sp, { corner_radius = "5.0", spacing = "10" },
    { corner_radius = "5", spacing = "10" }), "numeric revert clears dirty")
  local touched = { corner_radius = true, appearance = true, focus_model = true }
  local resolver = function(id)
    if id == "appearance" then return { keys = { "appearance" }, apply = { fade = true } } end
    if id == "corner_radius" then return { keys = { "corner_radius" }, apply = { skip_wallpaper = true } } end
    if id == "focus_model" then return { keys = { "focus_model" }, immediate = true } end
  end
  local pending = Changes.pending(touched,
    { appearance = "light", corner_radius = "6", focus_model = "click" },
    { appearance = "auto", corner_radius = "5", focus_model = "follow" },
    resolver)
  H.ok(pending.appearance and pending.corner_radius, "deferred settings count as pending")
  H.ok(pending.focus_model, "hook-only behavior settings also count as pending")

  local gui = assert(U.read(S.ROOT .. "/lib/settings/gui.lua"))
  H.contains(gui, "local function change_setting(id, updates, opts)",
    "Settings exposes one central change_setting writer")
  H.contains(gui, "local SETTING_SPECS = {", "Settings central descriptor registry exists")
  H.contains(gui, "local function recompute_pending()",
    "pending state recomputes from touched ids and the committed snapshot")
  H.contains(gui, "local rebuild = opts.rebuild == true or spec.rebuild == true",
    "UI rebuild is a descriptor concern, not per-control ad hoc logic")
  H.contains(gui, "corner_radius = { keys = { \"corner_radius\" }",
    "rounding is tracked by the central registry")
  H.contains(gui, "week_start = { keys = { \"week_start\" }",
    "week start is tracked by the central registry")
  H.contains(gui, 'lock_wallpaper = {',
    "lock/login wallpaper tracks as one visual setting")
  H.contains(gui, "local cur_desktop = tostring(current.login_use_desktop or \"1\") ~= \"0\"",
    "lock wallpaper compares active custom vs desktop modes semantically")
  H.contains(gui, 'render = "clock"',
    "date/time settings use the fast clock renderer descriptor")
  H.contains(gui, "render_profile_identity",
    "profile updates rerender login identity on Apply")
  H.contains(gui, 'focus_browser_on_open = { keys = { "focus_browser_on_open" }, immediate = true }',
    "browser-focus preference is tracked as a hook-only pending setting")
  H.contains(gui, 'lock_timeout", "dim_timeout", "screen_off_timeout", "suspend_timeout"',
    "idle timers use the hook-only spec table")
  H.contains(gui, "after_change = restart_idle_timer, on_reset = restart_idle_timer",
    "idle timer hooks run on Apply and Reset")
  H.contains(gui, "SettingsChanges.pending(state.touched_settings",
    "central pending recompute uses SettingsChanges")
  H.contains(gui, "state.pending_apply = SettingsPending.merge(state.pending_apply, opts)",
    "central pending apply still coalesces through SettingsPending")
  H.contains(gui, "local css = css_for(state.applied_theme or state.theme)",
    "Settings window CSS keeps the committed appearance until Apply")
  H.contains(gui, "state.applied_theme = state.theme",
    "Settings updates its committed appearance only on Apply/Reset")
  H.contains(gui, "state.preview_theme = opts.theme_override or T.load({ preview = true })",
    "deferred Settings edits resolve only a preview theme")
  H.contains(gui, "local preview = state.preview_theme or t",
    "Appearance widgets keep applied chrome and a separate preview palette")
  H.contains(gui, "strip:pack_start(make_swatch(preview[key]",
    "Palette preview updates immediately from the preview theme")
  local theme_src = assert(U.read(S.ROOT .. "/lib/signal/theme.lua"))
  H.contains(theme_src, "if opts.preview then",
    "theme load supports a non-writing preview mode")
  H.contains(theme_src, "auto, err = Auto.palette(wp, t.appearance or \"auto\", t.palette_variant)",
    "preview mode resolves the palette without writing theme.auto.conf")
  local rc_start = assert(gui:find("local function rebuild_content", 1, true))
  local rc_end = assert(gui:find("function rebuild_all", rc_start, true))
  local rebuild_src = gui:sub(rc_start, rc_end - 1)
  H.not_contains(rebuild_src, "state.theme = T.load()",
    "rebuilding Settings keeps the applied theme instead of loading pending raw")
  H.contains(rebuild_src, "state.preview_theme = T.load({ preview = true })",
    "Settings rebuild resolves only the preview theme")
  H.contains(gui, "local function reset_pending()", "Reset restores the change baseline")
  H.contains(gui, "local function restore_avatar_snapshot()",
    "Reset and close restore previewed avatar media")
  H.contains(gui, "state.touched_settings = {}", "Reset clears the touched setting set")
  H.contains(gui, "local function has_resettable_changes()",
    "Reset availability includes every dirty setting")
  H.contains(gui, "local resettable = has_resettable_changes()",
    "footer Reset button follows all resettable divergences")
  H.contains(gui, "if state.profile_flush then pcall(state.profile_flush) end",
    "Apply and Reset flush pending profile drafts before committing/discarding")
  H.contains(gui, "local function descriptor_apply_opts(spec)",
    "descriptor apply flags, rebuild, and renderer mode are centralized")
  H.contains(gui, 'render_fn = function() return T.render_clock_settings(T.load()) end',
    "clock renderer mode uses the fast clock renderer")
  -- All display/theme/window visual settings stay deferred with fade apply.
  H.not_contains(gui, "LIVE_THEME", "no visual settings bypass the deferred apply path")
  H.contains(gui, 'appearance = { keys = { "appearance" },\n    apply = { restart_wallpaper = true, fade = true }, rebuild = true }',
    "appearance mode requires apply")
  H.contains(gui, 'theme_mode = { keys = { "theme_mode", "name" }, apply = COMMON_THEME',
    "palette mode requires apply")
  H.contains(gui, 'corner_radius = { keys = { "corner_radius" }, apply = { skip_wallpaper = true } }',
    "rounding requires apply")
  H.contains(gui, 'prompt_style = { keys = { "prompt_style" }, apply = COMMON_THEME }',
    "prompt style requires apply")
  H.contains(gui, 'win_opacity = { keys = { "win_opacity" }, apply = COMMON_THEME }',
    "window opacity requires apply")
  H.contains(gui, 'niri_shadow = { keys = { "niri_shadow" }, apply = COMMON_THEME',
    "window shadows require apply")
  local theme_src = assert(U.read(S.ROOT .. "/lib/signal/theme.lua"))
  H.contains(theme_src, "spacing_double = format_num(spacing_num * 2)",
    "fast clock renderer supplies Waybar spacing placeholder")
  H.contains(theme_src, "waybar_output = waybar_output,",
    "fast clock renderer supplies Waybar output placeholder")
  H.contains(theme_src, "login_fit = require(\"signal.login_bg\").login_fit(t),",
    "fast clock renderer supplies ReGreet wallpaper fit placeholder")
  -- Footer composition: Apply appears to the right of Reset only with pending
  -- changes; Reset stays right-aligned otherwise.
  H.contains(gui, "footer_actions:set_halign(Gtk.Align.END)",
    "footer actions align to the right edge")
  H.contains(gui, 'footer_actions:pack_start(reset_btn',
    "Reset appears first in the right-aligned footer action box")
  H.contains(gui, 'footer_actions:pack_start(apply_btn',
    "Apply sits to the right of Reset when shown")
  H.contains(gui, "state.apply_button:set_visible(count > 0)",
    "Apply is removed from layout when nothing is pending")
  H.contains(gui, "state.apply_button:set_no_show_all(count == 0)",
    "initial show_all does not reveal Apply when nothing is pending")
  -- Controls no longer write config directly; everything routes through
  -- change_setting (the only T.set_many calls are inside change_setting/reset).
  local writes = 0
  for _ in gui:gmatch("T%.set_many%(") do writes = writes + 1 end
  H.ok(writes <= 3, "direct theme.conf writes are centralized (found " .. writes .. ")")
end

tests["Settings preview theme resolves pending palette without writing the auto cache"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local img = tmp .. "/preview.png"
    assert(U.run("convert -size 32x18 xc:'#ff9e5e' " .. U.shell_quote(img)),
      "create preview palette fixture")
    local base = assert(U.read(S.THEME_DEFAULT))
    base = base:gsub("\nwallpaper=[^\n]*", "\nwallpaper=" .. img, 1)
    base = base:gsub("\npalette_variant=[^\n]*", "\npalette_variant=inverted", 1)
    local cfg_dir = tmp .. "/.config/signal-de"
    U.mkdir(cfg_dir)
    assert(U.write(cfg_dir .. "/theme.conf", base))
    local code = [[
      local S = require("signal")
      local T = require("signal.theme")
      local U = require("signal.util")
      local preview = T.load({ preview = true })
      assert(preview.bg and preview.appearance, "preview did not resolve")
      assert(not U.exists(S.THEME_AUTO), "preview wrote theme.auto.conf")
      local full = T.load()
      assert(full.bg and U.exists(S.THEME_AUTO), "committed load did not write auto cache")
      local original = T.load_raw().corner_radius
      T.set_raw_override(T.load_raw())
      T.set_many({ corner_radius = "9" })
      assert(T.load_raw().corner_radius == "9", "draft override not visible")
      assert(not U.read(S.THEME_CONF):find("corner_radius=9", 1, true),
        "draft wrote committed theme.conf")
      T.clear_raw_override()
      assert(T.load_raw().corner_radius == original,
        "clearing draft did not restore committed config")
      print("PREVIEW_OK", preview.palette_variant or "", full.bg ~= nil)
    ]]
    local env = env_prefix(tmp, { "LUA_PATH=" .. lua_path() })
    local ok, _, out = U.run(env .. " timeout 30 lua5.4 -e " .. U.shell_quote(code),
      { log = "/dev/null" })
    if not ok then error("preview theme test failed:\n" .. tostring(out), 0) end
    H.contains(out, "PREVIEW_OK", "preview resolves without mutating auto cache")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Settings diffs each change against its original value so reverts clear the counter"] = function()
  local SP = require("signal.settings_pending")
  local orig = {
    corner_radius = "5", bg = "#141210", focus_model = "follow",
    display_outputs = "{}",
  }
  -- A changed value counts as pending.
  H.eq(SP.diff_state("corner_radius", { corner_radius = "6" }, orig), "changed",
    "rounding differs from its original")
  -- Reverting to the original value clears it.
  H.eq(SP.diff_state("corner_radius", { corner_radius = "5" }, orig), "original",
    "rounding matches its original again")
  -- Color settings are keyed "color:<name>" but diff against the raw color key.
  H.eq(SP.diff_state("color:bg", { bg = "#000000" }, orig), "changed",
    "a changed colour differs from its original")
  H.eq(SP.diff_state("color:bg", { bg = "#141210" }, orig), "original",
    "a colour reverted to its original clears")
  -- Plain theme keys diff directly.
  H.eq(SP.diff_state("focus_model", { focus_model = "click" }, orig), "changed",
    "focus model differs from its original")
  -- Display settings (position, scale, primary, arrangement) diff together as
  -- the single display_outputs JSON value.
  local moved = { display_outputs = '{"p":{"HDMI-A-1":{"position":"0,0"}}}' }
  H.eq(SP.diff_state("display:HDMI-A-1:position", moved, orig), "changed",
    "a moved monitor differs from its original arrangement")
  H.eq(SP.diff_state("display:arrangement", moved, orig), "changed",
    "the arrangement setting shares the display_outputs value")
  H.eq(SP.diff_state("display:arrangement", { display_outputs = "{}" }, orig), "original",
    "an arrangement reverted to the original clears")
  H.eq(SP.diff_state("display:HDMI-A-1:primary", { display_outputs = "{}" }, orig), "original",
    "a primary selection reverted to the original clears")
  -- Keys with no original value (avatar/profile) always count.
  H.eq(SP.diff_state("avatar", {}, orig), "untracked",
    "settings without a raw value are not diffed and stay pending")
  -- A missing current value (not written yet) never reads as a revert.
  H.eq(SP.diff_state("corner_radius", {}, orig), "changed",
    "a missing current value still counts as changed")
end

tests["Waybar dropdown width scales with virtual resolution and caps at 480px"] = function()
  local UI = require("signal.ui")
  -- Driven by the logical (virtual) screen width, not the physical output mode:
  -- 1920 logical keeps the 420px minimum; wider virtual screens cap at 480px.
  H.eq(UI.dropdown_width(12, 1920), 420, "1920 logical width stays at the minimum")
  H.eq(UI.dropdown_width(12, 2560), 480, "2560 logical width caps at 480px")
  H.eq(UI.dropdown_width(12, 3072), 480, "3072 logical width caps at 480px")
  H.eq(UI.dropdown_width(12, 3840), 480, "wider virtual widths stay capped")
  H.eq(UI.dropdown_width(12, 5120), 480, "5K virtual width stays capped")
  H.eq(UI.dropdown_width(12, 2194), 479, "just below the cap follows the formula")
  H.eq(UI.dropdown_width(18, 3072), 720, "larger interface font scales the cap")
  H.eq(UI.dropdown_width(nil, 3072), 480, "missing font size falls back to 12pt")
  local uikit = assert(U.read(S.ROOT .. "/lib/signal/uikit.lua"))
  H.contains(uikit, "return UI.dropdown_width(m.base_font, SW)",
    "uikit dropdown_width delegates to the shared formula")
end

tests["Firefox-family integration check recognizes variants and repairs missing profiles"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local code = [[
      local Firefox = require("signal.firefox")
      local U = require("signal.util")
      local S = require("signal")
      U.mkdir(S.USER_CONFIG .. "/firefox")
      assert(U.write(S.USER_CONFIG .. "/firefox/userChrome.css", "css\n"))
      U.mkdir(S.HOME .. "/.mozilla/firefox/test.default")
      assert(U.write(S.HOME .. "/.mozilla/firefox/test.default/prefs.js", ""))
      U.mkdir(S.HOME .. "/.mozilla/native-messaging-hosts")
      assert(U.write(S.HOME .. "/.mozilla/native-messaging-hosts/signal-de.media_bridge.json",
        '{"name":"signal-de.media_bridge"}'))
      local check = Firefox.integration_check("firefox-esr.desktop")
      assert(check and check.kind == "firefox" and check.family == "firefox")
      assert(#check.profiles == 1 and check.needed and not check.installed)
      for _, id in ipairs({ "firefox.desktop", "iceweasel.desktop", "icecat.desktop" }) do
        local c = Firefox.integration_check(id)
        assert(c and c.kind == "firefox" and c.family == "firefox", id)
        assert(c.needed and not c.installed, id)
      end
      for _, id in ipairs({ "chromium.desktop", "google-chrome.desktop", "brave-browser.desktop" }) do
        local c = Firefox.integration_check(id)
        assert(c and c.kind == "native" and c.installed and not c.needed, id)
      end
      local logs = {}
      local count = Firefox.sync(false, function(line) logs[#logs + 1] = line end)
      assert(count == 1, tostring(count))
      local after = Firefox.integration_check("firefox-esr.desktop")
      assert(after and after.installed and not after.needed and after.native_host,
        "integration should be complete after sync")
      assert(U.exists(S.HOME .. "/.mozilla/native-messaging-hosts/signal_de.media_bridge.json"))
      assert(not U.exists(S.HOME .. "/.mozilla/native-messaging-hosts/signal-de.media_bridge.json"))
      local manifest = assert(U.read(S.HOME .. "/.mozilla/native-messaging-hosts/signal_de.media_bridge.json"))
      assert(manifest:find('"name":"signal_de.media_bridge"', 1, true))
      local name = require("signal.json").decode(manifest).name
      assert(name and not name:find("-", 1, true))
      assert(U.exists(S.HOME .. "/.mozilla/firefox/test.default/extensions/" ..
        "signal-de-media-bridge@signal-de.local/manifest.json"))
      -- A second Firefox variant profile is detected under its own root and
      -- marks the preferred Iceweasel integration incomplete until synced.
      U.mkdir(S.HOME .. "/.mozilla/iceweasel/iw.default")
      assert(U.write(S.HOME .. "/.mozilla/iceweasel/iw.default/prefs.js", ""))
      local ice = Firefox.integration_check("iceweasel.desktop")
      assert(ice and #ice.profiles == 2 and ice.needed and not ice.installed)
      print("FIREFOX_INTEGRATION_OK")
    ]]
    local ok, _, out = run_isolated(tmp,
      "lua5.4 -e " .. U.shell_quote(code), { "LUA_PATH=" .. lua_path() }, 20)
    if not ok then error("Firefox integration check failed:\n" .. tostring(out), 0) end
    H.contains(out, "FIREFOX_INTEGRATION_OK", "variant detection and sync")
    local gui = assert(U.read(S.ROOT .. "/lib/media/gui.lua"))
    H.contains(gui, 'kind = "integration"', "media dropdown has one-click integration button")
    H.contains(gui, "Firefox.sync", "integration button installs the browser bridge")
    H.contains(gui, "refresh_integration()", "media dropdown checks preferred browser integration")
    H.ok(not gui:find("Nothing playing", 1, true),
      "media dropdown never renders a Nothing playing placeholder")
    H.contains(gui, "if L.now then", "media dropdown hides the Now Playing header when empty")
    H.contains(gui, "if L.divider_y then",
      "media dropdown collapses the media divider when empty")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["install preserves an explicit preferred-app choice over the recommended app"] = function()
  local Rec = require("signal.recommended_apps")
  -- No explicit default → install sets the recommended app.
  H.eq(Rec.keep_user_choice(nil, "firefox-esr.desktop", true), false,
    "no explicit default lets install set the recommended app")
  -- Explicit default equals the recommended app → re-assert (idempotent).
  H.eq(Rec.keep_user_choice("firefox-esr.desktop", "firefox-esr.desktop", true), false,
    "recommended app already being default is re-asserted")
  -- Explicit, different, still installed → keep the user's choice.
  H.eq(Rec.keep_user_choice("librewolf.desktop", "firefox-esr.desktop", true), true,
    "explicit installed choice is preserved")
  -- Explicit, different, but uninstalled → fall back to the recommended app.
  H.eq(Rec.keep_user_choice("librewolf.desktop", "firefox-esr.desktop", false), false,
    "stale explicit choice falls back to the recommended app")
  local src = assert(U.read(S.ROOT .. "/lib/signal/recommended_apps.lua"))
  H.contains(src, "M.keep_user_choice(explicit, id, Apps.find(explicit) ~= nil)",
    "install_selected consults keep_user_choice before setting a default")
end

tests["autostart lists and toggles user and system startup apps"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local udir = tmp .. "/.config/autostart"
    local sdir = tmp .. "/xdg/autostart"
    U.mkdir(udir)
    U.mkdir(sdir)
    assert(U.write(udir .. "/geary-autostart.desktop",
      "[Desktop Entry]\nType=Application\nName=Geary\nExec=geary --gapplication-service\n"))
    assert(U.write(sdir .. "/foo.desktop",
      "[Desktop Entry]\nType=Application\nName=Foo\nExec=foo\n"))
    assert(U.write(sdir .. "/service.desktop",
      "[Desktop Entry]\nType=Application\nName=System Daemon\nExec=daemon\nNoDisplay=true\nX-GNOME-Autostart-Phase=Initialization\n"))
    assert(U.write(sdir .. "/tool.desktop",
      "[Desktop Entry]\nType=Application\nName=Tool\nExec=tool\nNoDisplay=true\n"))
    local code = [[
      local A = require("signal.autostart")
      local U = require("signal.util")
      local function entry(id)
        for _, e in ipairs(A.list()) do if e.id == id then return e end end
        return nil
      end
      local home = os.getenv("HOME")
      assert(entry("geary-autostart.desktop").enabled, "user entry enabled")
      assert(entry("foo.desktop").enabled, "system entry enabled")
      assert(not entry("foo.desktop").user, "system entry is not a user override")
      -- System services and NoDisplay tools are all listed (user can override).
      assert(entry("service.desktop"), "system service listed")
      assert(not entry("service.desktop").user, "system service is a system entry")
      assert(entry("tool.desktop"), "NoDisplay background tool listed")
      -- Disable/re-enable the user entry in place (Hidden toggled).
      A.set_enabled("geary-autostart.desktop", false)
      assert(not entry("geary-autostart.desktop").enabled, "user entry disabled")
      A.set_enabled("geary-autostart.desktop", true)
      assert(entry("geary-autostart.desktop").enabled, "user entry re-enabled")
      -- Disable a system entry: a user override is written; enabling removes it.
      A.set_enabled("foo.desktop", false)
      assert(not entry("foo.desktop").enabled, "system entry disabled via override")
      assert(U.exists(home .. "/.config/autostart/foo.desktop"), "override written")
      A.set_enabled("foo.desktop", true)
      assert(not U.exists(home .. "/.config/autostart/foo.desktop"), "override removed")
      print("AUTOSTART_OK")
    ]]
    local ok, _, out = run_isolated(tmp, "lua5.4 -e " .. U.shell_quote(code), {
      "LUA_PATH=" .. lua_path(),
      "XDG_CONFIG_DIRS=" .. tmp .. "/xdg",
    }, 20)
    if not ok then error("autostart test failed:\n" .. tostring(out), 0) end
    H.contains(out, "AUTOSTART_OK", "autostart toggle round-trip")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["terminal candidates include Signal's Alacritty wrapper but not internal apps"] = function()
  local Apps = require("signal.apps")
  local saved = Apps._entries
  local function mk(id, cat)
    return { id = id, name = id, categories = { [cat] = true }, mimes = {}, no_display = false }
  end
  local list = {
    mk("signal-de-alacritty.desktop", "TerminalEmulator"),
    mk("Alacritty.desktop", "TerminalEmulator"),
    mk("signal-de-settings.desktop", "Settings"),
  }
  local by_id = {}
  for _, e in ipairs(list) do by_id[e.id] = e end
  Apps._entries = { list = list, by_id = by_id }
  local ids = {}
  for _, c in ipairs(Apps.candidates("terminal")) do ids[#ids + 1] = c.id end
  Apps._entries = saved
  local function has(t, v) for _, x in ipairs(t) do if x == v then return true end end return false end
  H.ok(has(ids, "signal-de-alacritty.desktop"),
    "Signal's Alacritty wrapper is a terminal candidate")
  H.ok(has(ids, "Alacritty.desktop"), "Alacritty is a terminal candidate")
  H.ok(not has(ids, "signal-de-settings.desktop"), "Signal Settings is not a terminal")
end

tests["preferred app table covers every role and recognizes Firefox forks"] = function()
  local Preferred = require("signal.preferred_apps")
  local Firefox = require("signal.firefox")
  local function has(list, id)
    for _, v in ipairs(list) do if v == id then return true end end
    return false
  end
  local browser_ids = {}
  for _, role in ipairs(Preferred.roles()) do
    H.ok(#role.apps > 0, role.id .. " has candidate apps")
    local pref = Preferred.preferred_id(role.id)
    H.ok(pref ~= nil, role.id .. " has a preferred app")
    local listed = false
    for _, app in ipairs(role.apps) do
      H.ok(app.id and app.id:match("%.desktop$"), role.id .. " ids are desktop entries")
      if app.id == pref and app.preferred then listed = true end
      if role.id == "browser" then browser_ids[#browser_ids + 1] = app.id end
    end
    H.ok(listed, role.id .. " preferred id is marked in its app list")
  end
  -- The Firefox forks are detectable browser candidates (the gap we closed).
  for _, id in ipairs({
    "librewolf.desktop", "io.gitlab.librewolf-community.desktop",
    "waterfox.desktop", "net.waterfox.waterfox.desktop",
    "floorp.desktop", "one.ablaze.floorp.desktop",
    "zen.desktop", "app.zen_browser.zen.desktop",
    "mullvadbrowser.desktop", "net.mullvad.MullvadBrowser.desktop",
  }) do
    H.ok(has(browser_ids, id), "browser list includes " .. id)
    local kind = Firefox.browser_kind(id)
    H.ok(kind and kind.kind == "firefox", id .. " classifies as Firefox-family")
  end
  for _, id in ipairs({ "chromium.desktop", "brave-browser.desktop", "vivaldi-stable.desktop" }) do
    local kind = Firefox.browser_kind(id)
    H.ok(kind and kind.kind == "native", id .. " classifies as native (no bridge)")
  end
  -- recommended_apps.lua stays consistent: every installable app with a role
  -- provides the desktop entry that preferred_apps marks as preferred.
  local Recommended = require("signal.recommended_apps")
  local function app_roles(app)
    if app.roles and #app.roles > 0 then return app.roles end
    return app.role and { app.role } or {}
  end
  for _, app in ipairs(Recommended.APPS) do
    for _, role_id in ipairs(app_roles(app)) do
      local pref = Preferred.preferred_id(role_id)
      H.ok(pref ~= nil, app.id .. " role " .. role_id .. " has a preferred id")
      local in_desktop = false
      for _, id in ipairs(app.desktop_ids or {}) do if id == pref then in_desktop = true end end
      local role_id_matches = app.role_desktop_ids and app.role_desktop_ids[role_id] == pref
      H.ok(in_desktop or role_id_matches,
        app.id .. " provides the preferred desktop id for " .. role_id)
    end
  end
end

tests["GTK entry points run directly under Lua 5.3 without a wrapper re-exec"] = function()
  local ok, _, listing = U.run("find " .. U.shell_quote(S.ROOT .. "/bin") ..
    " -maxdepth 1 -type f -name 'signal-de-*' -exec grep -l " ..
    U.shell_quote('require("signal.gtk_launcher")') ..
    " {} + 2>/dev/null", { log = "/dev/null" })
  H.ok(ok and listing and listing ~= "", "found GTK entry points")
  local count = 0
  for path in listing:gmatch("[^\n]+") do
    count = count + 1
    local src = assert(U.read(path))
    H.eq(src:match("^[^\n]+"), "#!/usr/bin/env lua5.3",
      path .. " starts directly under Lua 5.3")
  end
  H.ok(count >= 16, "checked all GTK entry points")
  local launcher = assert(U.read(S.ROOT .. "/lib/signal/gtk_launcher.lua"))
  H.contains(launcher, 'if _VERSION == "Lua 5.3" then',
    "gtk_launcher has a direct Lua 5.3 branch")
  H.contains(launcher, "SIGNAL_ROOT=",
    "Lua 5.4 fallback passes the resolved root to the child")
end

tests["runtime version is resolved lazily instead of spawning git on startup"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local stub_dir = tmp .. "/stub"
    U.mkdir(stub_dir)
    local git_log = tmp .. "/git.log"
    local git_stub = stub_dir .. "/git"
    assert(U.write(git_stub, "#!/bin/sh\n" ..
      "if [ -n \"$SIGNAL_GIT_LOG\" ]; then echo \"$*\" >> \"$SIGNAL_GIT_LOG\"; fi\n" ..
      "exit 0\n"))
    U.run("chmod +x " .. U.shell_quote(git_stub), { log = "/dev/null" })
    local code = [[
      local S = require("signal")
      local U = require("signal.util")
      local log = os.getenv("SIGNAL_GIT_LOG")
      print("before=" .. tostring(U.exists(log)))
      print("raw=" .. tostring(rawget(S, "VERSION")))
      print("after_raw=" .. tostring(U.exists(log)))
      local version = S.VERSION
      print("after_access=" .. tostring(U.exists(log)))
      print("version=" .. tostring(version))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "SIGNAL_GIT_LOG=" .. git_log,
        "PATH=" .. stub_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      }, 15)
    if not ok then error("lazy version probe failed:\n" .. tostring(out), 0) end
    H.contains(out, "before=false", "require signal does not run git")
    H.contains(out, "raw=nil", "VERSION is not precomputed during require")
    H.contains(out, "after_raw=false", "reading rawget leaves VERSION lazy")
    H.contains(out, "after_access=true", "accessing S.VERSION invokes git")
    H.contains(out, "version=0.1.0", "version resolves through the normal fallback")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["filesystem fast paths avoid shelling out for existing dirs and cached outputs"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local mkdir_bin = assert(U.which("mkdir"))
    local stub_dir = tmp .. "/stub"
    U.mkdir(stub_dir)
    local mkdir_log = tmp .. "/mkdir.log"
    local mkdir_stub = stub_dir .. "/mkdir"
    assert(U.write(mkdir_stub, "#!/bin/sh\n" ..
      "echo \"$*\" >> \"$SIGNAL_MKDIR_LOG\"\n" ..
      "exec " .. U.shell_quote(mkdir_bin) .. " \"$@\"\n"))
    U.run("chmod +x " .. U.shell_quote(mkdir_stub), { log = "/dev/null" })
    U.mkdir(tmp .. "/existing")
    local niri_log = tmp .. "/niri.log"
    local niri_stub = stub_dir .. "/niri-sde"
    assert(U.write(niri_stub, "#!/bin/sh\n" ..
      "echo \"$*\" >> \"$SIGNAL_NIRI_LOG\"\n" ..
      "echo '{}'\n"))
    U.run("chmod +x " .. U.shell_quote(niri_stub), { log = "/dev/null" })
    U.mkdir(tmp .. "/.config/signal-de")
    local fixture = '{"eDP-1":{"name":"eDP-1","make":"Signal","model":"Test",' ..
      '"serial":"1","current_mode":0,"modes":[{"width":1920,"height":1200}],' ..
      '"logical":{"x":0,"y":0,"width":1536,"height":960,"scale":1.25}}}'
    assert(U.write(tmp .. "/.config/signal-de/outputs.json", fixture))
    local code = [[
      local U = require("signal.util")
      local D = require("signal.display")
      local home = os.getenv("HOME")
      U.mkdir(home .. "/existing")
      U.mkdir(home .. "/missing")
      local out = D.primary_output({ display_outputs = "{}" }, { cached = true })
      print("PRIMARY=" .. tostring(out and out.name))
      local text = assert(U.read(home .. "/.config/signal-de/outputs.json"))
      print("REWRITE_SAME=" .. tostring(D.write_cache_text(text)))
      print("REWRITE_CHANGED=" .. tostring(D.write_cache_text('{"x":{}}')))
    ]]
    local ok, _, out = run_isolated(tmp, "timeout 10 lua5.4 -e " ..
      U.shell_quote(code), {
        "LUA_PATH=" .. lua_path(),
        "SIGNAL_MKDIR_LOG=" .. mkdir_log,
        "SIGNAL_NIRI_LOG=" .. niri_log,
        "PATH=" .. stub_dir .. ":" .. (os.getenv("PATH") or "/usr/bin:/bin"),
      }, 15)
    if not ok then error("filesystem/cache probe failed:\n" .. tostring(out), 0) end
    H.contains(out, "PRIMARY=eDP-1", "primary output comes from the cached snapshot")
    H.contains(out, "REWRITE_SAME=false", "identical outputs cache is not rewritten")
    H.contains(out, "REWRITE_CHANGED=true", "changed outputs cache is written")
    local mkdir_calls = U.read(mkdir_log) or ""
    H.not_contains(mkdir_calls, "/existing", "existing directory avoids mkdir subprocess")
    H.contains(mkdir_calls, "/missing", "missing directory still gets created")
    H.not_contains(U.read(niri_log) or "", "msg",
      "cached UI geometry does not query Niri")
    H.ok(U.exists(tmp .. "/missing"), "missing directory was created")
    local watch = assert(U.read(S.ROOT .. "/lib/cli/display_watch.lua"))
    H.contains(watch, "Display.write_cache_text(out, data)",
      "display-watch refreshes the shared outputs cache on hot-plug")
    local uikit = assert(U.read(S.ROOT .. "/lib/signal/uikit.lua"))
    H.contains(uikit, "Display.primary_output(nil, { cached = true })",
      "UIKit sizes surfaces from the cached output snapshot")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["dropdown UIs defer backend snapshots until after first paint"] = function()
  local files = {
    wifi = assert(U.read(S.ROOT .. "/lib/wifi/gui.lua")),
    bluetooth = assert(U.read(S.ROOT .. "/lib/bluetooth/gui.lua")),
    media = assert(U.read(S.ROOT .. "/lib/media/gui.lua")),
    calendar = assert(U.read(S.ROOT .. "/lib/calendar/gui.lua")),
    calendar_cli = assert(U.read(S.ROOT .. "/lib/cli/calendar.lua")),
    overview = assert(U.read(S.ROOT .. "/lib/cli/overview.lua")),
    uikit = assert(U.read(S.ROOT .. "/lib/signal/uikit.lua")),
  }
  H.contains(files.uikit, "M.DEFER_AFTER_PRESENT_MS = 16",
    "deferred callbacks wait for the first frame")
  for _, name in ipairs({ "wifi", "bluetooth", "media", "calendar" }) do
    local src = files[name]
    local present = assert(src:find("UIKit.present", 1, true), name .. " presents surface")
    local deferred = assert(src:find("UIKit.after_present", 1, true),
      name .. " defers backend work")
    H.ok(deferred > present, name .. " defers work until after present")
    H.contains(src, "state.loading", name .. " paints a loading state")
  end
  H.not_contains(files.wifi, "\n  refresh_networks()\n",
    "Wi-Fi does not snapshot before Gtk.main")
  H.contains(files.wifi, "Loading networks…", "Wi-Fi loading placeholder")
  H.not_contains(files.bluetooth, "\n  refresh_devices()\n",
    "Bluetooth does not query BlueZ before Gtk.main")
  H.contains(files.bluetooth, "Loading devices…", "Bluetooth loading placeholder")
  H.not_contains(files.media, "\n  refresh_all()\n",
    "Media does not query PipeWire before Gtk.main")
  H.not_contains(files.media, "\n  refresh_integration()\n",
    "Media does not scan browsers before Gtk.main")
  H.contains(files.media, "Loading audio devices…", "Media loading placeholder")
  H.not_contains(files.calendar, "\n  refresh_data()\n",
    "Calendar does not load event caches before Gtk.main")
  H.contains(files.calendar, "C.spawn_sync_if_needed", "Calendar sync is requested after paint")
  H.not_contains(files.calendar_cli, "spawn_sync_if_needed",
    "Calendar CLI no longer blocks on account/sync probes before opening")
  H.not_contains(files.overview, "Apps.refresh()",
    "overview does not discard the Apps cache on every open")
end

tests["screenshot notifications open the saved image when clicked"] = function()
  local Shot = require("cli.screenshot")
  local cmd = Shot.notify_command("/tmp/Signal shot.png", {
    notify = "/usr/bin/notify-send",
    open_bin = "/repo/bin/signal-de-screenshot",
  })
  H.contains(cmd, "--action=", "screenshot notification registers an action")
  H.contains(cmd, "default=Open", "notification uses a titled default Open action")
  H.contains(cmd, "--wait", "notification waits for the click action")
  H.contains(cmd, "[ \"$action\" = default ]", "only the Open action triggers opening")
  H.contains(cmd, "--open", "click handler calls the screenshot opener")
  H.contains(cmd, "/repo/bin/signal-de-screenshot", "click handler uses the helper path")
  H.contains(cmd, "'/tmp/Signal shot.png'", "paths with spaces are shell-quoted")
  local screen_cmd = Shot.screen_command("/tmp/Signal shot.png", "DP-1", {
    grim = "/usr/bin/grim",
  })
  H.contains(screen_cmd, "-o 'DP-1'", "screen capture targets the focused output")
  H.contains(screen_cmd, "-c", "screen capture includes the pointer like Niri")
  local window_cmd = Shot.window_command("/tmp/Signal shot.png", {
    niri = "/usr/bin/niri-sde",
  })
  H.contains(window_cmd, "screenshot-window", "window capture uses Niri's window screenshot action")
  H.contains(window_cmd, "--path '/tmp/Signal shot.png'", "window capture writes the exact saved path")
  local src = assert(U.read(S.ROOT .. "/lib/cli/screenshot.lua"))
  H.contains(src, 'Apps.get("images")', "opening uses the configured image viewer role")
  H.contains(src, "Apps.launch_entry(id, { path })", "opens the screenshot in the image viewer")
  H.contains(src, "U.spawn_detached", "notification wait runs detached")
  H.contains(src, "M.notify_command(file", "screenshot uses the clickable notification command")
  H.contains(src, "dismiss_new_niri_notification", "window captures replace Niri's non-actionable notification")
  local bindings = assert(U.read(S.ROOT .. "/config/niri/bindings.kdl"))
  H.contains(bindings, 'spawn "signal-de-screenshot" "--screen"',
    "Print uses the clickable screen screenshot path")
  H.contains(bindings, 'spawn "signal-de-screenshot" "--window"',
    "Ctrl+Print uses the clickable window screenshot path")
  H.contains(bindings, 'Alt+Print hotkey-overlay-title="Screenshot area" { spawn "signal-de-screenshot"; }',
    "Alt+Print keeps the clickable area screenshot path")
  local notif = assert(U.read(S.ROOT .. "/lib/cli/init.lua"))
  H.contains(notif, "function M.notify", "generic notify helper remains available")

  -- Niri: Super-hold helper renders before every other compositor element.
  local patch = assert(U.read(S.ROOT ..
    "/patches/niri-26.04-opacity-fade.patch"))
  local helper = assert(patch:find("Signal: the Super-hold shortcut helper is always the highest", 1, true))
  local pointer = assert(patch:find("// The pointer goes on the top.", 1, true))
  local layers = assert(patch:find("// The overlay layer elements go next.", 1, true))
  H.ok(helper < pointer, "helper is pushed above the pointer")
  H.ok(helper < layers, "helper is pushed above layer-shell Waybar dropdowns")
  H.not_contains(patch, "Draw the hotkey overlay on top (text first = topmost).",
    "helper is no longer pushed below fades/locks/screenshot UI")
end

tests["background tray detects windowless apps and skips existing tray icons"] = function()
  local BA = require("signal.background_apps")
  local entries = {
    { id = "io.bassi.Amberol.desktop", name = "Amberol", icon = "io.bassi.Amberol",
      exec = "amberol %U", categories = { Music = true } },
    { id = "org.telegram.desktop._abc.desktop", name = "Telegram",
      icon = "org.telegram.desktop", exec = "/home/x/Telegram -- %U" },
    { id = "librewolf.desktop", name = "LibreWolf", icon = "librewolf",
      exec = "/usr/share/librewolf/librewolf %u", categories = { WebBrowser = true } },
    { id = "com.flectar.mail.desktop", name = "Flectar Mail",
      icon = "com.flectar.mail", exec = "/usr/bin/flectar-mail %U" },
    { id = "com.flectar.mail.calendar.desktop", name = "Flectar Calendar",
      icon = "com.flectar.mail", exec = "/usr/bin/flectar-mail --calendar %U" },
    { id = "foot-server.desktop", name = "Foot Server", icon = "foot",
      exec = "foot --server", terminal = true },
    { id = "audacity.desktop", name = "Audacity", icon = "audacity",
      exec = "env GDK_BACKEND=x11 audacity %F", categories = { Audio = true } },
    { id = "org.gnome.TextEditor.desktop", name = "Text Editor",
      icon = "org.gnome.TextEditor", exec = "gnome-text-editor %U" },
  }
  local ps = [[
    100     1 Ss   amberol
    101   100 S    amberol-helper
    200     1 Ssl  /usr/share/librewolf/librewolf
    201   200 S    /usr/share/librewolf/librewolf -contentproc -parentPid 200
    300     1 S    /home/x/Telegram -- %U
    400     1 S    /usr/bin/flectar-mail %U
    401     1 S    /usr/bin/flectar-mail --calendar %U
    500     1 Ss   python3 /usr/share/system-config-printer/applet.py
    600     1 S    audacity
    700     1 S    gnome-text-editor
    701   700 S    gnome-text-editor-helper
  ]]
  local processes = BA.parse_processes(ps)
  local windows = {
    { id = 1, pid = 200, app_id = "librewolf", title = "Browser" },
    { id = 2, pid = 701, app_id = "org.gnome.TextEditor", title = "Note" },
  }
  local apps = BA.background_apps(entries, processes, windows)
  local ids, by_id = {}, {}
  for _, app in ipairs(apps) do
    ids[#ids + 1] = app.id
    by_id[app.id] = app
  end
  table.sort(ids)
  H.eq(table.concat(ids, ","), table.concat({
    "audacity.desktop", "com.flectar.mail.desktop",
    "io.bassi.Amberol.desktop", "org.telegram.desktop._abc.desktop",
  }, ","), "windowless apps are detected without windowed apps or terminals")
  H.eq(by_id["com.flectar.mail.desktop"].name, "Flectar Mail",
    "duplicate role desktop entries prefer the primary app")
  H.ok(by_id["librewolf.desktop"] == nil, "browser window excludes its process tree")
  H.ok(by_id["org.gnome.TextEditor.desktop"] == nil,
    "window process child tree excludes the app")
  H.ok(by_id["audacity.desktop"] ~= nil, "env-wrapped desktop Exec still matches")

  local filtered = BA.filter_existing_sni(apps, { "org.telegram.desktop" })
  local filtered_ids = {}
  for _, app in ipairs(filtered) do filtered_ids[#filtered_ids + 1] = app.id end
  H.ok(not table.concat(filtered_ids, ","):find("telegram", 1, true),
    "apps already exposing a StatusNotifierItem are skipped")
  H.ok(table.concat(filtered_ids, ","):find("Amberol", 1, true),
    "apps without tray support remain")
  -- Telegram's SNI Id is "TelegramDesktop"; a PID match must also suppress it.
  local by_pid = BA.filter_existing_sni(apps, {}, { 300 })
  local pid_ids = {}
  for _, app in ipairs(by_pid) do pid_ids[#pid_ids + 1] = app.id end
  H.ok(not table.concat(pid_ids, ","):find("telegram", 1, true),
    "existing tray process PID suppresses the duplicate background item")

  H.eq(by_id["io.bassi.Amberol.desktop"].categories.Music, true,
    "background app entries keep categories for icon fallback")
  local tree = BA.descendant_pids({ 100 }, processes)
  H.eq(table.concat(tree, ","), "100,101",
    "closing an app includes its child processes")
  H.eq(BA.terminate_command({ 100, 201 }, "TERM"), "kill -TERM 100 201",
    "close command terminates the full process tree")
  H.eq(BA.terminate_command({ 100 }, "KILL"), "kill -KILL 100",
    "escalation command force-closes the app")
  H.ok(BA.process_start(tonumber((U.read("/proc/self/stat") or ""):match("^(%d+)"))),
    "process start token detects live PIDs")
  local scan = BA.scan_apps(entries, processes, windows)
  local windowed_ids = {}
  for _, app in ipairs(scan.windowed) do windowed_ids[#windowed_ids + 1] = app.id end
  table.sort(windowed_ids)
  H.eq(table.concat(windowed_ids, ","),
    "librewolf.desktop,org.gnome.TextEditor.desktop",
    "window scan exposes currently windowed apps separately")
  local keys = {
    [301] = "301:1", [302] = "302:1", [303] = "303:1",
    [304] = "304:1", [305] = "305:1",
  }
  local fresh_apps = {
    { id = "starting.desktop", pids = { 301 } },
    { id = "closed.desktop", pids = { 302 } },
    { id = "mixed.desktop", pids = { 304, 305 } },
  }
  H.eq(#BA.filter_closed_windows(fresh_apps, {}, keys), 0,
    "freshly launched windowless apps stay hidden before their first window")
  local seen = {}
  BA.mark_windowed(seen, { 301, 302, 305 }, keys)
  local closed = BA.filter_closed_windows(fresh_apps, seen, keys)
  local closed_ids = {}
  for _, app in ipairs(closed) do closed_ids[#closed_ids + 1] = app.id end
  H.eq(table.concat(closed_ids, ","), "starting.desktop,closed.desktop,mixed.desktop",
    "apps with a previously seen window appear after closing it")
  H.eq(#BA.filter_closed_windows({
    { id = "relaunched.desktop", pids = { 301 } },
  }, seen, { [301] = "301:99" }), 0,
    "a relaunched process instance stays hidden until it opens a window")

  local daemon = assert(U.read(S.ROOT .. "/lib/cli/background_tray.lua"))
  H.contains(daemon, "org.kde.StatusNotifierItem", "bridge exposes SNI items")
  H.contains(daemon, "org.kde.StatusNotifierWatcher", "bridge registers with the tray watcher")
  H.contains(daemon, "Apps.launch_entry(current.id)",
    "clicking a background tray icon relaunches the app")
  H.contains(daemon, "existing_sni_info", "bridge skips apps with native tray icons")
  H.contains(daemon, "GetConnectionUnixProcessID",
    "bridge maps existing tray items to their process PIDs")
  H.contains(daemon, "get_unique_name", "each bridge item uses its own bus connection")
  H.contains(daemon, "Re-register after a Waybar/watcher restart",
    "source documents watcher re-registration")
  H.contains(daemon, "com.canonical.dbusmenu",
    "right-click menu uses the DBusMenu interface Waybar consumes")
  H.contains(daemon, '"/MenuBar"', "tray items publish a real menu object path")
  H.not_contains(daemon, "/NO_MENU", "empty placeholder menu path is gone")
  H.contains(daemon, "GetLayout", "menu layout returns the Quit action")
  H.contains(daemon, "close_app(current)", "activating the menu item closes the app")
  H.contains(daemon, "BA.descendant_pids", "close targets the whole app process tree")
  H.contains(daemon, "TrayIcons.resolve", "bridge resolves fixed tray icon variants")
  H.contains(daemon, "IconPixmap", "bridge supplies fixed tray pixmaps")
  H.contains(daemon, '"NewIcon"', "appearance changes refresh the tray icon")
  H.contains(daemon, "BA.mark_windowed(SEEN_WINDOWS, app.pids)",
    "bridge tracks process instances that have had a real window")
  H.contains(daemon, "BA.filter_closed_windows(apps, SEEN_WINDOWS)",
    "bridge only shows apps after their window closes while still running")
  H.contains(daemon, "background-tray-seen",
    "bridge persists windowed process state across restarts")
  local autostart = assert(U.read(S.ROOT .. "/config/niri/autostart.kdl"))
  H.contains(autostart, "signal-de-background-tray",
    "background tray bridge starts with the session")
  local session = assert(U.read(S.ROOT .. "/lib/signal/session.lua"))
  H.contains(session, '"signal-de-background-tray"',
    "background tray command is linked into the session")
end

tests["dropdown prefetch starts backend queries before loading the GTK GUI"] = function()
  local function assert_order(path, first_needle, second_needle, label)
    local src = assert(U.read(S.ROOT .. path))
    local first = assert(src:find(first_needle, 1, true), label .. " has " .. first_needle)
    local second = assert(src:find(second_needle, 1, true), label .. " has " .. second_needle)
    H.ok(first < second, label .. " starts prefetch before GUI import")
  end
  assert_order("/lib/cli/wifi.lua", "N.snapshot_begin({ wired = true })",
    '"wifi.gui"', "Wi-Fi CLI")
  assert_order("/lib/cli/bluetooth.lua", "B.devices_begin()",
    '"bluetooth.gui"', "Bluetooth CLI")
  assert_order("/lib/cli/media.lua", "A.snapshot_begin(true)",
    '"media.gui"', "Media CLI")
  assert_order("/lib/cli/calendar.lua", "C.dropdown_snapshot()",
    '"calendar.gui"', "Calendar CLI")

  local function fake_pipe(text)
    return {
      read = function() return text end,
      close = function() end,
    }
  end
  local N = require("signal.network")
  local networks, st, wired = N.snapshot_finish({
    wired = true,
    handles = {
      radio = fake_pipe("enabled:enabled\n"),
      devs = fake_pipe("wlp1s0:wifi:connected:Home\n"),
      list = fake_pipe("*:Home:80:WPA2:AA\n"),
      conns = fake_pipe("Home:802-11-wireless\n"),
      eth = fake_pipe(""),
    },
  })
  H.eq(st.enabled, true, "prefetched Wi-Fi radio status")
  H.eq(#networks, 1, "prefetched network list")
  H.eq(networks[1].ssid, "Home", "prefetched active SSID")
  H.eq(wired, nil, "prefetched wired summary absent when no active ethernet")

  local A = require("signal.audio")
  local snap = A.snapshot_finish({
    with_media = true,
    handles = {
      volume = fake_pipe("Volume: 0.42\n"),
      default = fake_pipe("sink1\n"),
      sinks = fake_pipe('[{"name":"sink1","properties":{"node.name":"node1"},"description":"Speaker"}]'),
      cards = fake_pipe("[]"),
      media = fake_pipe(""),
    },
  })
  H.ok(math.abs(snap.volume - 0.42) < 0.001, "prefetched volume")
  H.eq(snap.outputs[1].name, "Speaker", "prefetched output device")
  H.ok(snap.media and snap.media.available == false, "prefetched media state")

  local B = require("signal.bluetooth")
  local devices, bst = B.devices_finish({
    available = true,
    status = {
      available = true, controller = true, powered = true,
      discovering = false, alias = "", address = "",
      connected_count = 0, connected_name = "",
    },
    candidates = {
      {
        addr = "AA:BB:CC:DD:EE:FF", line_name = "Headset",
        paired = true, connected = false, needs_info = true,
      },
    },
    info_handles = {
      fake_pipe("Alias: Headset\nPaired: yes\nTrusted: yes\nIcon: audio-headset\n"),
    },
  })
  H.eq(bst.powered, true, "prefetched Bluetooth status")
  H.eq(#devices, 1, "prefetched Bluetooth device list")
  H.eq(devices[1].name, "Headset", "prefetched Bluetooth device name")

  local wifi = assert(U.read(S.ROOT .. "/lib/wifi/gui.lua"))
  H.contains(wifi, "loading = opts.prefetch == nil",
    "Wi-Fi only shows loading when prefetch is unavailable")
  H.contains(wifi, "N.snapshot_finish(prefetched)",
    "Wi-Fi GUI consumes the prefetched snapshot")
  local bt = assert(U.read(S.ROOT .. "/lib/bluetooth/gui.lua"))
  H.contains(bt, "B.devices_finish(prefetched)",
    "Bluetooth GUI consumes the prefetched snapshot")
  local media = assert(U.read(S.ROOT .. "/lib/media/gui.lua"))
  H.contains(media, "A.snapshot_finish(opts.prefetch)",
    "Media GUI consumes the prefetched snapshot")
  local calendar = assert(U.read(S.ROOT .. "/lib/calendar/gui.lua"))
  H.contains(calendar, "local snapshot = opts.snapshot",
    "Calendar GUI consumes the prefetched snapshot")
end

tests["Waybar window module stays clickable with search and pointer icons"] = function()
  local W = require("cli.waybar_window")
  local empty = W.payload(nil, { rise = -1200, font = "Source Sans Pro" })
  H.contains(empty.text, W.SEARCH_GLYPH, "empty module shows a search glyph")
  H.not_contains(empty.text, W.POINTER_GLYPH, "empty module does not show a pointer")
  H.contains(empty.text, 'font_family="Material Icons"', "search glyph uses Material Icons")
  H.contains(empty.text, 'rise="-1200"', "icon rise matches the Waybar icon metrics")
  H.contains(empty.text, "\u{200b}", "standalone icon keeps the zero-width line-box reference")
  H.eq(empty.class, "empty", "empty module gets the muted empty class")
  H.eq(empty.tooltip, "Search and switch between open windows",
    "empty module keeps the window-search tooltip")

  local focused = W.payload({
    title = "Signal <Notes> & More", app_id = "app", is_focused = true,
  }, { rise = -1200, font = "Source Sans Pro" })
  H.contains(focused.text, W.POINTER_GLYPH, "focused label shows the mouse pointer glyph")
  H.not_contains(focused.text, W.SEARCH_GLYPH, "focused label replaces the search glyph")
  H.contains(focused.text, "\u{2002}Signal &lt;Notes&gt; &amp; More",
    "focused label follows the pointer with consistent icon spacing and escaping")
  H.eq(focused.class, "focused", "focused label gets the focused class")
  H.eq(focused.tooltip, "Search and switch between open windows",
    "focused module still advertises window search on click")

  local app_only = W.payload({ title = "", app_id = "Alacritty", is_focused = true }, {})
  H.contains(app_only.text, W.POINTER_GLYPH, "app id fallback shows the pointer glyph")
  H.contains(app_only.text, "Alacritty", "app id fallback is rendered")

  local unfocused = W.payload({ title = "Hidden", app_id = "app", is_focused = false }, {})
  H.contains(unfocused.text, W.SEARCH_GLYPH, "non-focused window falls back to search")
  H.not_contains(unfocused.text, "Hidden", "non-focused title is not shown")

  local long = W.payload({ title = string.rep("a", 300), app_id = "app", is_focused = true }, {})
  H.contains(long.text, "…", "long titles end in an ellipsis")
  H.ok(#long.text < 500, "long title markup stays bounded")

  local cfg = assert(U.read(S.ROOT .. "/config/waybar/config.jsonc.tmpl"))
  local start = assert(cfg:find('"custom/window"', 1, true))
  local finish = assert(cfg:find('"tray"', start, true))
  local block = cfg:sub(start, finish - 1)
  H.contains(block, '"escape": false', "window module permits Pango markup")
  H.not_contains(block, '"hide-empty-text"', "search icon prevents empty-module hiding")
  H.not_contains(block, '"max-length"', "markup is not truncated mid-span by Waybar")
  H.contains(block, '"on-click": "signal-de-overview --scope windows"',
    "clicking the icon, pointer or title opens window search")
  local style = assert(U.read(S.ROOT .. "/config/waybar/style.css.tmpl"))
  H.contains(style, "#custom-window.empty", "empty search module uses the muted style")
end

tests["metapackage version advances past a higher installed version with an epoch"] = function()
  local Meta = require("signal.meta_package")
  H.eq(Meta.next_version("", { base = "0.1.0", timestamp = "100" }),
    "0.1.0+100", "fresh metapackage version")
  H.eq(Meta.next_version("0.2.0+999", { base = "0.1.0", timestamp = "100" }),
    "1:0.1.0+100", "higher installed version gets an epoch bump")
  H.eq(Meta.next_version("0.1.0+100", { base = "0.1.0", timestamp = "100" }),
    "0.1.0+100.1", "same-second collision uses a suffix")
  H.eq(Meta.next_version("1:0.1.0+100", { base = "0.1.0", timestamp = "101" }),
    "1:0.1.0+101", "existing epoch is preserved")
  H.eq(Meta.next_version("1:0.2.0+999", { base = "0.1.0", timestamp = "100" }),
    "2:0.1.0+100", "existing epoch bumps when base version moved backwards")
end

return tests
