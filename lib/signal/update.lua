-- Signal self-update: check a git checkout for newer commits, pull, then
-- re-run the idempotent installer so changed dependencies/source recipes and
-- optional recommended applications are rebuilt before asking for logout.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.STATE_FILE = S.CACHE .. "/update-state.json"
M.CHECK_PID = S.CACHE .. "/update-check.pid"
M.PROGRESS_FILE = S.CACHE .. "/install-progress.json"
M.CHECK_AGE = 6 * 3600

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function proc_alive(pid, needle)
  pid = tonumber(pid)
  if not pid then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find(needle or "signal-de-update", 1, true) ~= nil
end

local function read_progress()
  local text = U.read(M.PROGRESS_FILE)
  if not text or text == "" then return nil end
  local ok, data = pcall(function() return require("signal.json").decode(text) end)
  if ok and type(data) == "table" then return data end
  return nil
end

local function progress_snapshot(prog)
  local steps = {}
  for i, step in ipairs(type(prog.steps) == "table" and prog.steps or {}) do
    if type(step) == "table" then
      steps[i] = {
        title = tostring(step.title or ""),
        detail = tostring(step.detail or ""),
        status = tostring(step.status or "pending"),
        summary = tostring(step.summary or ""),
      }
    end
  end
  local out = {
    total = tonumber(prog.total) or #steps,
    index = tonumber(prog.index) or 0,
    title = tostring(prog.title or ""),
    detail = tostring(prog.detail or ""),
    status = tostring(prog.status or "preparing"),
    progress_detail = tostring(prog.progress_detail or ""),
    elapsed = tonumber(prog.elapsed) or 0,
    steps = steps,
  }
  local fraction = tonumber(prog.fraction)
  if fraction then out.fraction = math.max(0, math.min(1, fraction)) end
  return out
end

local function progress_message(prog)
  local index = tonumber(prog.index) or 0
  local total = tonumber(prog.total) or 0
  if index > 0 then
    local text = string.format("Step %02d/%02d · %s", index, total,
      tostring(prog.title or ""))
    local detail = tostring(prog.progress_detail or "")
    if detail ~= "" and detail ~= tostring(prog.detail or "") then
      text = text .. " — " .. detail
    end
    return text
  end
  local detail = tostring(prog.detail or "")
  if detail ~= "" then return "Updating Signal… · " .. detail end
  return "Updating Signal…"
end

local function git(args, root)
  local cmd = "git -C " .. U.shell_quote(root or S.ROOT) .. " " .. args
  return U.run(cmd, { log = "/dev/null" })
end

local function short_hash(rev, root)
  local ok, _, out = git("rev-parse --short " .. U.shell_quote(rev) ..
    " 2>/dev/null", root)
  if ok then return U.trim(out) end
  return ""
end

local function file_sha(path)
  if not path or not U.exists(path) then return "" end
  local ok, _, out = U.run("sha256sum " .. U.shell_quote(path) .. " 2>/dev/null",
    { log = "/dev/null" })
  if ok then return U.trim(out):match("^([0-9a-fA-F]+)") or "" end
  return ""
end

function M.read_state()
  local text = U.read(M.STATE_FILE)
  if not text or text == "" then return nil end
  local ok, data = pcall(function() return require("signal.json").decode(text) end)
  if ok and type(data) == "table" then return data end
  return nil
end

function M.write_state(data)
  U.mkdir(S.CACHE)
  local ok, json = pcall(function()
    return require("signal.json").encode(data)
  end)
  if not ok or not json then return false end
  U.write(M.STATE_FILE, json .. "\n")
  return true
end

local function plural(count, singular, plural_form)
  return tostring(count) .. " " .. (count == 1 and singular or (plural_form or (singular .. "s")))
end

function M.is_running(state)
  state = state or M.read_state()
  if not state or state.phase ~= "updating" then return false end
  return proc_alive(state.pid, "signal-de-update")
end

-- If the background updater died (crash, logout, SIGKILL), stop showing an
-- "Updating Signal…" state forever and surface the failure in Settings.
function M.reconcile_state()
  local state = M.read_state()
  if state and state.phase == "updating" and not M.is_running(state) then
    state.phase = "error"
    state.last_result = false
    state.message = "Update stopped unexpectedly — see update log"
    state.updated_at = os.time()
    state.pid = nil
    M.write_state(state)
  end
  return state
end

-- Combine the update check state with local build drift into one status
-- description. `level` is one of "ok", "info", "warn", "error", or "busy".
-- `action` describes what Update needs to do to become current and `detail`
-- carries extra explanation.
function M.status_info(state, opts)
  opts = opts or {}
  state = state or M.read_state() or {}
  local info = { level = "ok", text = "Up to date", action = nil, detail = nil }
  if state.phase == "updating" then
    local prog = state.progress
    if type(prog) == "table" and (tonumber(prog.index) or 0) > 0 then
      info.text = progress_message(prog)
    else
      info.text = state.message or "Updating Signal…"
    end
    info.level = "busy"
    return info
  end
  if state.phase == "error" then
    info.level = "error"
    info.text = state.message or "Update failed — see update log"
    return info
  end
  if state.phase == "done" and state.needs_logout then
    info.level = "warn"
    info.text = "Updated — log out and back in to apply"
    info.action = "logout"
    return info
  end
  if state.phase == "done" then
    info.text = state.message or "Updated — ready"
    return info
  end
  -- Local build state (checkout ahead of installed build, patch drift).
  -- Only evaluated for real check states or when the caller supplies it, so
  -- a bare "not checked yet" state stays neutral.
  local build = opts.build_info
  if build == nil and build ~= false then
    local ok, value = pcall(function()
      return require("signal.build_info").status()
    end)
    build = ok and value or nil
  end
  local build_stale = type(build) == "table" and build.stale == true
  local local_only = state.local_only
  local behind = tonumber(state.behind) or 0
  local dirty = state.dirty == true
  if state.error and not state.available and not local_only then
    info.level = "error"
    info.text = state.message or state.error
    info.action = "retry"
    return info
  end
  if state.available and behind > 0 then
    info.level = "info"
    info.text = plural(behind, "update") .. " available"
    if dirty then info.text = info.text .. " · local changes present" end
    info.action = dirty and "commit-or-stash" or "pull"
    local details = {}
    if state.target then details[#details + 1] = "from " .. tostring(state.target) end
    if dirty then details[#details + 1] = "commit or stash before pulling" end
    if build_stale and build.reasons and #build.reasons > 0 then
      details[#details + 1] = table.concat(build.reasons, "; ")
    end
    info.detail = #details > 0 and table.concat(details, " · ") or nil
    return info
  end
  if build_stale then
    info.level = "warn"
    info.text = "Rebuild needed"
    local reasons = build.reasons or {}
    info.detail = #reasons > 0 and table.concat(reasons, "; ") or nil
    info.action = "rebuild"
    return info
  end
  if local_only then
    info.level = "info"
    info.text = state.message or "Local source only — Update will rebuild locally"
    info.action = "rebuild-local"
    return info
  end
  if state.checked_at then
    if dirty then
      info.level = "info"
      info.text = "Up to date · uncommitted local changes"
      info.detail = "Update will rebuild the local working copy"
      info.action = "rebuild-local"
    else
      info.text = "Up to date"
    end
    return info
  end
  info.text = "Not checked yet"
  return info
end

function M.status_text(state, opts)
  return M.status_info(state, opts).text
end

function M.check(opts)
  opts = opts or {}
  local log = opts.log or function() end
  local root = opts.root or S.ROOT
  local prev = M.read_state() or {}
  local state = {}
  for k, v in pairs(prev) do state[k] = v end
  state.checked_at = os.time()
  state.phase = prev.phase == "updating" and "updating" or "idle"
  state.available = false
  state.behind = 0
  state.ahead = 0
  state.dirty = false
  state.error = nil
  state.local_only = false
  if not U.which("git") then
    state.local_only = true
    state.message = "Git is not installed — Update will reinstall from local source"
    M.write_state(state)
    return state
  end
  if not U.exists(root .. "/.git") then
    state.local_only = true
    state.message = "Not a git checkout — Update will reinstall from local source"
    M.write_state(state)
    return state
  end
  local ok_rem, _, remotes = git("remote 2>/dev/null", root)
  local remote = nil
  if ok_rem then
    for line in (remotes or ""):gmatch("[^\n]+") do
      local name = U.trim(line)
      if name ~= "" then
        if name == "origin" or not remote then remote = name end
      end
    end
  end
  if not remote then
    state.local_only = true
    state.message = "No git remote — Update will reinstall from local source"
    M.write_state(state)
    return state
  end
  state.remote = remote
  log("Checking " .. remote .. " for updates…")
  local ok_fetch, _, fetch_out = U.run(
    "git -C " .. U.shell_quote(root) .. " fetch --quiet --prune " ..
    U.shell_quote(remote), { log = "/dev/null" })
  if not ok_fetch then
    state.local_only = true
    state.remote_error = U.trim(fetch_out):match("[^\n]+") or "fetch failed"
    state.message = "Could not contact update remote — Update will reinstall from local source"
    M.write_state(state)
    return state
  end
  local target
  local ok_up, _, upstream = git("rev-parse --abbrev-ref --symbolic-full-name @{u} 2>/dev/null", root)
  if ok_up and U.trim(upstream) ~= "" then
    target = U.trim(upstream)
  else
    local ok_br, _, branch = git("rev-parse --abbrev-ref HEAD 2>/dev/null", root)
    local branch_name = ok_br and U.trim(branch) or "main"
    local candidates = {
      remote .. "/" .. branch_name, remote .. "/main", remote .. "/master", remote .. "/HEAD",
    }
    for _, cand in ipairs(candidates) do
      local ok_v = git("rev-parse --verify --quiet " .. U.shell_quote(cand) .. " >/dev/null 2>&1", root)
      if ok_v then target = cand; break end
    end
  end
  if not target then
    state.local_only = true
    state.message = "No tracked branch on remote — Update will reinstall from local source"
    M.write_state(state)
    return state
  end
  state.target = target
  local ok_cnt, _, cnt = git("rev-list --left-right --count HEAD..." ..
    U.shell_quote(target) .. " 2>/dev/null", root)
  local behind, ahead = 0, 0
  if ok_cnt then
    local ahead_count, behind_count = U.trim(cnt):match("^(%d+)%s+(%d+)")
    ahead = tonumber(ahead_count) or 0
    behind = tonumber(behind_count) or 0
  end
  state.behind = behind
  state.ahead = ahead
  state.head = short_hash("HEAD", root)
  state.remote_head = short_hash(target, root)
  local ok_st, _, status = git("status --porcelain 2>/dev/null", root)
  state.dirty = ok_st and U.trim(status) ~= ""
  state.available = behind > 0
  if state.available then
    state.message = plural(behind, "update") .. " available"
  else
    state.message = "Up to date"
  end
  if state.dirty then state.message = state.message .. " · local changes present" end
  M.write_state(state)
  return state
end

local function pid_alive(pid_file)
  local pid = tonumber((U.read(pid_file) or ""):match("^%s*(%d+)"))
  if not pid then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local st = stat:match("^%d+ %(.*%) (%a)")
  if not st or st == "Z" then return false end
  local cmd = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return cmd:find("signal-de-update", 1, true) ~= nil
end

function M.spawn_check(force)
  local bin = S.ROOT .. "/bin/signal-de-update"
  if not U.exists(bin) then return false end
  local state = M.reconcile_state()
  if state and state.phase == "updating" then return false end
  if pid_alive(M.CHECK_PID) then return false end
  U.mkdir(S.LOGS)
  local args = "--check --quiet" .. (force and " --force" or "")
  local inner = "echo $$ > " .. U.shell_quote(M.CHECK_PID) ..
    "; exec " .. U.shell_quote(bin) .. " " .. args
  os.execute("setsid sh -c " .. U.shell_quote(inner) .. " >> " ..
    U.shell_quote(S.LOGS .. "/update-check.log") .. " 2>&1 < /dev/null &")
  return true
end

function M.maybe_background_check(log)
  if log then log("checking for Signal updates in the background") end
  local state = M.reconcile_state()
  local now = os.time()
  if state and state.phase == "updating" then return false end
  if state and state.checked_at and (now - (tonumber(state.checked_at) or now)) < M.CHECK_AGE then
    return false
  end
  if not U.which("git") or not U.exists(S.ROOT .. "/.git") then return false end
  local ok, _, remotes = git("remote 2>/dev/null")
  if not ok or U.trim(remotes) == "" then return false end
  return M.spawn_check(false)
end

local function fail(message)
  local state = M.read_state() or {}
  state.phase = "error"
  state.last_result = false
  state.message = message
  state.updated_at = os.time()
  state.needs_logout = false
  state.pid = nil
  M.write_state(state)
  return false, message
end

local function start_updating_state(fields)
  local st = {}
  for k, v in pairs(fields or {}) do st[k] = v end
  st.phase = "updating"
  st.pid = own_pid()
  st.started_at = os.time()
  st.updated_at = st.started_at
  st.needs_logout = false
  st.available = false
  st.progress = nil
  M.write_state(st)
  return st
end

-- Tail a file as it is written, emitting complete lines to the update log.
local function pump_file(path, offset, partial, emit)
  local f = io.open(path, "r")
  if not f then return offset, partial end
  f:seek("set", offset)
  local chunk = f:read("*a") or ""
  local new_offset = f:seek() or offset
  f:close()
  if chunk == "" then return new_offset, partial end
  partial = partial .. chunk
  while true do
    local nl = partial:find("\n", 1, true)
    if not nl then break end
    local line = partial:sub(1, nl - 1)
    partial = partial:sub(nl + 1)
    emit(line)
  end
  return new_offset, partial
end

-- Fetch the upstream tracking branch and fast-forward the working copy only
-- when needed. Used by `./signal update`; returns true with status
-- "local"/"current"/"pulled", or false with an error for dirty diverged trees.
function M.update_working_copy(root, log)
  root = root or S.ROOT
  log = log or function() end
  if not U.which("git") or not U.exists(root .. "/.git") then
    log("not a git checkout — rebuilding working copy")
    return true, "local", "not a git checkout — rebuilding working copy"
  end
  local state = M.check({ log = log, root = root })
  if state.local_only then
    local message = state.message or "remote unavailable — rebuilding working copy"
    log(message)
    return true, "local", message
  end
  if (tonumber(state.behind) or 0) > 0 then
    if state.dirty then
      return false, "Local changes present — commit or stash before updating"
    end
    log("Pulling " .. tostring(state.behind) .. " upstream change" ..
      (state.behind == 1 and "" or "s") .. " from " .. tostring(state.target))
    local ok, _, out = U.run(
      "git -C " .. U.shell_quote(root) .. " merge --ff-only " ..
        U.shell_quote(state.target or ""),
      { log = "/dev/null" })
    if not ok then
      return false, "Could not pull latest changes: " ..
        U.truncate(U.trim(out), 160)
    end
    log("Latest changes pulled")
    local behind = tonumber(state.behind) or 0
    return true, "pulled", "pulled " .. behind .. " upstream change" ..
      (behind == 1 and "" or "s")
  end
  log("Already up to date")
  return true, "current", "Already up to date"
end

function M.apply(log, opts)
  log = log or function() end
  opts = opts or {}
  local root = opts.root or S.ROOT
  local install_cmd = opts.install_cmd or (root .. "/signal")
  U.mkdir(S.LOGS)
  local logfile = S.LOGS .. "/update.log"
  os.remove(logfile)
  local function emit(line)
    local text = tostring(line)
    local f = io.open(logfile, "a")
    if f then f:write(text .. "\n"); f:close() end
    log(text)
  end
  local prev = M.reconcile_state()
  if prev and prev.phase == "updating" and M.is_running(prev) then
    emit("An update is already running")
    return false, "An update is already running"
  end
  -- Publish the running state before the remote check so Settings shows live
  -- activity immediately instead of flashing back to the previous status.
  start_updating_state({ message = "Checking for updates…" })
  local state = M.check({ log = emit, root = root })
  local local_only = state.local_only == true
  if not local_only then
    if state.error and not state.available then
      local msg = state.message or state.error
      local cur = M.read_state() or {}
      cur.phase = "error"; cur.pid = nil; cur.message = msg
      cur.last_result = false; cur.updated_at = os.time()
      M.write_state(cur)
      return false, msg
    end
    if state.available then
      if state.dirty then
        return fail("Local changes present — commit or stash before updating")
      end
      start_updating_state({
        message = "Updating Signal…", checked_at = state.checked_at,
        remote = state.remote, target = state.target,
        head = state.head, remote_head = state.remote_head, local_only = false,
      })
      emit("Pulling latest Signal changes…")
      local ok_pull, _, pull_out = U.run(
        "git -C " .. U.shell_quote(root) .. " merge --ff-only " ..
          U.shell_quote(state.target or ""),
        { log = "/dev/null" })
      if not ok_pull then
        return fail("Could not pull latest changes: " .. U.truncate(U.trim(pull_out), 160))
      end
      emit("Latest changes pulled")
    else
      -- No upstream changes, but still run the installer so newly-selected
      -- recommended apps and any other pending choices are applied instead of
      -- short-circuiting to "Up to date".
      start_updating_state({
        message = "Already up to date — applying selections…",
        checked_at = state.checked_at,
        local_only = true,
      })
    end
  else
    emit(state.message or "Reinstalling from local source…")
    start_updating_state({
      message = "Reinstalling from local source…",
      checked_at = state.checked_at, local_only = true,
    })
  end
  local Choices = require("signal.install_choices")
  if #Choices.new_app_ids() > 0 then
    emit("New recommended apps are pending — choose them in Settings or run ./signal update")
  end
  local before_niri = file_sha("/usr/local/bin/niri-sde")
  local before_regreet = file_sha("/usr/local/bin/regreet-sde")
  -- Update.apply already fetched/pulled (or chose the local-only fallback);
  -- the installer runs the same update path with pulling already handled.
  local env = "SIGNAL_YES=1 SIGNAL_UPDATE=1 SIGNAL_UPDATE_PULLED=1"
  local cmd = env .. " " .. U.shell_quote(install_cmd) .. " update --yes"
  local run_log = S.LOGS .. "/update-install.log"
  local status_file = S.CACHE .. "/update-install.status"
  os.remove(run_log)
  os.remove(status_file)
  os.remove(M.PROGRESS_FILE)
  U.spawn(cmd, run_log, status_file)
  local offset, partial = 0, ""
  local last_progress, last_json = nil, nil
  local install_code = nil
  while true do
    offset, partial = pump_file(run_log, offset, partial, emit)
    local prog = read_progress()
    if prog then
      last_progress = progress_snapshot(prog)
      local cur = M.read_state() or {}
      cur.phase = "updating"
      cur.pid = own_pid()
      cur.started_at = cur.started_at or os.time()
      cur.progress = last_progress
      cur.message = progress_message(prog)
      local json = require("signal.json").encode(cur)
      if json ~= last_json then
        M.write_state(cur)
        last_json = json
      end
    end
    local done, code = U.spawn_done(status_file)
    if done then install_code = code; break end
    os.execute("sleep 0.30")
  end
  os.execute("sleep 0.05")
  offset, partial = pump_file(run_log, offset, partial, emit)
  if partial ~= "" then emit(partial) end
  local final_prog = read_progress()
  if final_prog then last_progress = progress_snapshot(final_prog) end
  os.remove(status_file)
  os.remove(run_log)
  os.remove(M.PROGRESS_FILE)
  if install_code ~= 0 then
    local cur = M.read_state() or {}
    cur.progress = last_progress
    M.write_state(cur)
    return fail("Installer update failed (exit " .. tostring(install_code) ..
      ") — see ~/.cache/signal-de/logs/update.log")
  end
  local after_niri = file_sha("/usr/local/bin/niri-sde")
  local after_regreet = file_sha("/usr/local/bin/regreet-sde")
  local needs_logout = (before_niri ~= after_niri) or (before_regreet ~= after_regreet)
  local head = short_hash("HEAD", root)
  local final = M.read_state() or {}
  final.phase = "done"
  final.last_result = true
  final.available = false
  final.behind = 0
  final.dirty = false
  final.local_only = local_only
  final.needs_logout = needs_logout
  final.updated_at = os.time()
  final.installed_at = final.updated_at
  final.head = head
  final.remote_head = head
  final.pid = nil
  final.progress = last_progress
  if local_only then
    final.message = needs_logout
      and "Reinstalled from local source — log out and back in to use the new session components"
      or "Reinstalled from local source — ready"
  else
    final.message = needs_logout
      and "Updated — log out and back in to use the new session components"
      or "Updated — ready"
  end
  final.error = nil
  M.write_state(final)
  -- Record the installed build commit so upstream divergence notifications
  -- compare the installed revision with the remote-tracking branch.
  pcall(function() require("signal.build_info").record({ root = root }) end)
  emit(final.message)
  if opts.notify ~= false and U.which("notify-send") then
    os.execute("notify-send 'Signal' " .. U.shell_quote(final.message) ..
      " >/dev/null 2>&1 &")
  end
  return true, final.message, needs_logout
end

return M
