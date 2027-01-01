-- Signal Desktop — clean terminal installer (no curses/TUI).
-- Long command output is captured into per-step log files and stays collapsed;
-- interactive prompts let you retry failures or open any step log on demand.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")
local Sudo = require("signal.sudo")
local T = require("installer.term")

-- Steps capture stdout into their log file while nested commands append to the
-- same file; line buffering keeps summaries and command output in order.
io.stdout:setvbuf("line")
io.stderr:setvbuf("line")

local DRY = os.getenv("SIGNAL_DRY_RUN") == "1"
local REBUILD = os.getenv("SIGNAL_REBUILD") == "1"
local SKIP_NIRI = os.getenv("SIGNAL_SKIP_NIRI") == "1"
local FROM_SOURCE = os.getenv("SIGNAL_FROM_SOURCE") == "1"

local function existing_install()
  return U.exists(S.USER_CONFIG .. "/installed.json")
    or U.exists(S.USER_CONFIG .. "/install-choices.json")
    or U.exists(S.USER_CONFIG .. "/recommended-apps.json")
    or U.exists(S.THEME_CONF)
end

-- Re-running ./signal install on an existing setup reuses saved choices and rebuilds
-- the current working copy. `./signal update` also fast-forwards from the
-- upstream tracking branch before rebuilding; plain ./signal install never pulls.
local PULL_UPDATE = os.getenv("SIGNAL_UPDATE") == "1"
local UPDATE_MODE = PULL_UPDATE or existing_install()
local ASSUME_YES = os.getenv("SIGNAL_YES") == "1"
local NO_BROWSER_INTEGRATION = os.getenv("SIGNAL_BROWSER_INTEGRATION") == "0"
local INTEGRATE_BROWSERS = not NO_BROWSER_INTEGRATION

-- Login greeter home-access decisions, set by the permission questions asked
-- up front and consumed by the "Configure session" step. Defaults: grant the
-- minimal ACL; only clean up legacy group/chmod state when confirmed.
local GRANT_ACCESS = true
local REMOVE_GROUP = false
local RESET_HOME = false

-- Wording reflects the actual operation: `update` pulls upstream changes,
-- `install` on an existing setup rebuilds the working copy in place, and a
-- fresh install installs. None of these present themselves as "the installer".
local function plan_heading()
  if PULL_UPDATE then return "Update plan" end
  if UPDATE_MODE then return "Rebuild plan" end
  return "Installation plan"
end

local function confirm_question()
  if PULL_UPDATE then return "Proceed with update?" end
  if UPDATE_MODE then return "Proceed with rebuild?" end
  return "Proceed with installation?"
end

local function progress_heading()
  if PULL_UPDATE then return "Preparing update" end
  if UPDATE_MODE then return "Preparing rebuild" end
  return "Preparing installation"
end

local LUA_PATH = S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;"
local sudo_env_prefix = ""

local function lua_cmd(code)
  return sudo_env_prefix .. "LUA_PATH=" .. U.shell_quote(LUA_PATH) ..
    " lua5.4 -e " .. U.shell_quote(code)
end

local function opts_fields(log_file)
  return string.format("dry_run=%s, rebuild=%s, skip_niri=%s, from_source=%s, log_file=%s",
    tostring(DRY), tostring(REBUILD), tostring(SKIP_NIRI), tostring(FROM_SOURCE),
    log_file and U.shell_quote(log_file) or "nil")
end

local STEP_DEFS = {
  {
    title = "Check for updates",
    detail = "pull latest changes",
    only_update = true,
    kind = "check-updates",
  },
  {
    title = "Review recommended apps",
    detail = "choose optional applications · one per role or skip",
    interactive = true,
    kind = "recommended",
  },
  {
    title = "Download dependencies",
    detail = "bundled and selected-app sources",
    make = function()
      return lua_cmd(string.format([[
        local Rec = require("signal.recommended_apps")
        local ok, err, n, c = require("signal.download").download_all({
          dry_run=%s, skip_niri=%s,
          skip_regreet=not Rec.is_selected("regreet"), log=print,
        })
        if not ok then io.stderr:write(err .. "\n"); os.exit(1) end
        local okw, errw = require("signal.wallz").ensure(print, { dry_run=%s })
        if not okw then print("warning: " .. tostring(errw)) end
        print("sources ready (" .. n .. " downloaded, " .. c .. " cached)")
      ]], tostring(DRY), tostring(SKIP_NIRI), tostring(DRY)))
    end,
  },
  {
    title = "Bootstrap toolchain",
    detail = "build tools, Lua runtime, and Rust toolchain",
    make = function(log_file)
      local opts = opts_fields(log_file)
      return lua_cmd(string.format([[
        local D = require("signal.deps")
        local Build = require("signal.build")
        local Meta = require("signal.meta_package")
        local opts = { %s }
        local ok, err
        if opts.dry_run or opts.rebuild or opts.from_source then
          ok, err = Build.ensure_packages(print, {
            packages = D.bootstrap, %s
          })
        else
          ok, err = Meta.ensure(D.bootstrap, print, { log_file = opts.log_file })
        end
        if not ok then io.stderr:write(err .. "\n"); os.exit(1) end
        local okr, errr = Build.ensure_rustup(print, { %s })
        if not okr then io.stderr:write(errr .. "\n"); os.exit(1) end
        print("toolchain ready")
      ]], opts, opts, opts))
    end,
  },
  {
    title = "Install packages",
    detail = "system libraries and selected app packages",
    make = function(log_file)
      return lua_cmd(string.format([[
        local Build = require("signal.build")
        local Meta = require("signal.meta_package")
        local packages = Meta.package_list()
        local opts = { %s }
        local ok, err, installed, refreshed, built
        if opts.dry_run or opts.rebuild or opts.from_source then
          ok, err, built, installed, _, refreshed = Build.ensure_packages(print, {
            packages = packages, %s
          })
          if ok and not opts.dry_run then
            local okm, errm, mi, mr = Meta.ensure(packages, print, { log_file = opts.log_file })
            if not okm then io.stderr:write(errm .. "\n"); os.exit(1) end
            installed = (installed or 0) + (mi or 0)
            refreshed = (refreshed or 0) + (mr or 0)
          end
        else
          ok, err, installed, refreshed = Meta.ensure(packages, print, { log_file = opts.log_file })
        end
        if not ok then io.stderr:write(err .. "\n"); os.exit(1) end
        local summary = {}
        if opts.dry_run then
          if (installed or 0) > 0 then
            summary[#summary + 1] = "would install " .. installed .. " package" ..
              (installed == 1 and "" or "s")
          end
          if (refreshed or 0) > 0 then
            summary[#summary + 1] = "would refresh " .. refreshed .. " package" ..
              (refreshed == 1 and "" or "s")
          end
        else
          if (installed or 0) > 0 then
            summary[#summary + 1] = installed .. " installed"
          end
          if (refreshed or 0) > 0 then
            summary[#summary + 1] = refreshed .. " refreshed"
          end
          if (built or 0) > 0 then
            summary[#summary + 1] = built .. " built from source"
          end
        end
        if #summary > 0 then
          print("packages ready · " .. table.concat(summary, ", "))
        else
          print("packages ready")
        end
      ]], opts_fields(log_file), opts_fields(log_file)))
    end,
  },
  {
    title = "Build components",
    detail = "Niri, Alacritty, XWayland, and source-built apps",
    make = function(log_file)
      return lua_cmd(string.format([[
        local ok, err = require("signal.recommended_apps").install_selected(print, {
          dry_run=%s, rebuild=%s, log_file=%s,
        })
        if not ok then io.stderr:write(tostring(err) .. "\n"); os.exit(1) end
        local Build = require("signal.build")
        local okn, errn = Build.ensure_niri(print, { %s })
        if not okn then io.stderr:write(errn .. "\n"); os.exit(1) end
        local okx, errx = Build.ensure_xwayland(print, { %s })
        if not okx then io.stderr:write(errx .. "\n"); os.exit(1) end
        local oka, erra = Build.ensure_alacritty(print, { %s })
        if not oka then io.stderr:write(erra .. "\n"); os.exit(1) end
        local okg, errg = Build.ensure_gtklock(print, { %s })
        if not okg then io.stderr:write(errg .. "\n"); os.exit(1) end
        print("components ready")
      ]], tostring(DRY), tostring(REBUILD), U.shell_quote(log_file),
          opts_fields(log_file), opts_fields(log_file), opts_fields(log_file),
          opts_fields(log_file)))
    end,
  },
  {
    title = "Generate theme and caches",
    detail = "fonts, icons, wallpapers, palettes, and app configs",
    make = function()
      return lua_cmd(string.format([[
        local dry_run = %s
        local first_install = %s
        local update_mode = %s
        local ok, err = require("signal.icon_themes").install_all(print, { dry_run = dry_run })
        if not ok then io.stderr:write(tostring(err) .. "\n"); os.exit(1) end
        local W = require("signal.wallpapers")
        local okd, errd = W.install_defaults(print, {
          dry_run = dry_run, first_install = first_install,
        })
        if not okd then io.stderr:write(tostring(errd) .. "\n"); os.exit(1) end
        local okw, errw = require("signal.wallz").generate_thumbnails(print, {
          dry_run = dry_run,
        })
        if not okw then print("warning: " .. tostring(errw)) end
        require("signal.wallz").hash_index(print, { dry_run = dry_run })
        if dry_run then
          W.prepare_all(print, { dry_run = true })
          if update_mode then
            require("signal.cleanup").run(print, { dry_run = true })
          end
          print("would render theme and prepare wallpaper caches")
        else
          local t = require("signal.theme").render()
          print("rendered theme '" .. t.name .. "' (" .. t.accent .. ")")
          local okp, errp = W.prepare_all(print, { dry_run = false })
          if not okp then io.stderr:write(tostring(errp) .. "\n"); os.exit(1) end
          if update_mode then
            require("signal.cleanup").run(print, { dry_run = false })
          end
        end
        local okf, errf = require("signal.fonts").install_all(print, { dry_run = dry_run })
        if not okf then io.stderr:write(tostring(errf) .. "\n"); os.exit(1) end
        print("themes and caches ready")
      ]], tostring(DRY), tostring(not UPDATE_MODE), tostring(UPDATE_MODE)))
    end,
  },
  {
    title = "Configure session",
    detail = "desktop entry, portals, links, browser integration, preferred apps",
    make = function()
      return lua_cmd(string.format([[
        local ok, err = require("signal.session").install(print, {
          dry_run=%s, browser_integration=%s,
          grant_access=%s, remove_group=%s, reset_home=%s,
        })
        if not ok then io.stderr:write(err .. "\n"); os.exit(1) end
        require("signal.apps").configure_installed({ dry_run=%s }, print)
        local ok_seed, err_seed = require("signal.app_defaults").seed({ dry_run=%s }, print)
        if not ok_seed then io.stderr:write(tostring(err_seed) .. "\n"); os.exit(1) end
        print("hooks and defaults ready")
      ]], tostring(DRY), tostring(INTEGRATE_BROWSERS),
          tostring(GRANT_ACCESS), tostring(REMOVE_GROUP), tostring(RESET_HOME),
          tostring(DRY), tostring(DRY)))
    end,
  },
  {
    title = "Reload desktop",
    detail = "validate configuration and refresh the running session",
    make = function()
      return lua_cmd(string.format([[
        local ok = require("signal.reload").reload(print, { dry_run=%s })
        if not ok then io.stderr:write("reload failed\n"); os.exit(1) end
        print("desktop reloaded")
      ]], tostring(DRY)))
    end,
  },
}

local steps = {}
local step_titles = {}
for _, def in ipairs(STEP_DEFS) do
  if not (def.only_update and not PULL_UPDATE) then
    local n = #steps + 1
    step_titles[#step_titles + 1] = def.title
    steps[n] = {
      title = def.title,
      detail = def.detail,
      make = def.make,
      interactive = def.interactive,
      kind = def.kind,
      log_file = S.LOGS .. string.format("/step-%02d.log", n),
      status_file = S.LOGS .. string.format("/step-%02d.status", n),
    }
  end
end

T.set_step_titles(step_titles)

-- Set the resolved summary on the "Check for updates" step (update mode only).
local function set_check_summary(summary)
  for _, step in ipairs(steps) do
    if step.kind == "check-updates" then
      step.summary = summary
    end
  end
end

local PROGRESS_FILE = S.CACHE .. "/install-progress.json"
local progress_started_at = os.time()

-- Publish a compact snapshot for the Settings update card (and `signal-de-update
-- --status`) while the installer runs in the background.
local function write_progress(extra)
  extra = extra or {}
  local Json = require("signal.json")
  local snapshot = {}
  for i, step in ipairs(steps) do
    snapshot[i] = {
      title = step.title,
      detail = step.detail,
      status = step.status or "pending",
      summary = step.summary or "",
    }
  end
  local data = {
    version = 1,
    total = #steps,
    started_at = progress_started_at,
    updated_at = os.time(),
    index = extra.index or 0,
    title = extra.title or "Preparing update",
    detail = extra.detail or "",
    status = extra.status or "preparing",
    progress_detail = extra.progress_detail or "",
    elapsed = extra.elapsed or 0,
    steps = snapshot,
  }
  if extra.fraction then data.fraction = extra.fraction end
  local ok, encoded = pcall(Json.encode, data)
  if not ok then return end
  U.mkdir(S.CACHE)
  local tmp = PROGRESS_FILE .. ".tmp"
  if U.write(tmp, encoded .. "\n") then os.rename(tmp, PROGRESS_FILE) end
end

local function print_plan()
  T.header("Signal Desktop", "Debian stable · Niri session · themeable Wayland desktop")
  T.println("  " .. T.bold(plan_heading()))
  T.println("")
  for i, step in ipairs(steps) do
    if step.kind == "check-updates" then
      -- Resolved before the plan is shown; render it as already done. Show the
      -- step number but no "out of N" fraction, since it never runs in the block.
      T.command_done(i, #steps, step.title, step.summary or step.detail, 0,
        { no_elapsed = true, no_fraction = true })
    else
      T.plan_step(i, step.title, step.detail, #steps)
    end
  end
  T.println("")
  local mode
  if DRY and PULL_UPDATE then
    mode = "Dry run — would pull upstream changes, keep saved choices, and rebuild"
  elseif DRY and UPDATE_MODE then
    mode = "Dry run — would rebuild the current working copy with saved choices"
  elseif DRY then
    mode = "Dry run — no changes will be made"
  elseif PULL_UPDATE then
    mode = "Update — pull upstream changes, keep saved choices, rebuild changed components, and reload"
  elseif UPDATE_MODE then
    mode = "Rebuild — keep saved choices, rebuild the current working copy, and reload"
  elseif REBUILD then
    mode = "Rebuild — force all dependencies from source"
  else
    mode = "Install — skip satisfied dependencies"
  end
  T.println("  " .. T.dim(T.pad("Mode", 8)) .. mode)
  if SKIP_NIRI then
    T.println("  " .. T.dim(T.pad("Niri", 8)) .. "skipped (--skip-niri)")
  end
  if FROM_SOURCE then
    T.println("  " .. T.dim(T.pad("Source", 8)) .. "build Debian packages from downloaded sources")
  end
  T.println("  " .. T.dim(T.pad("Logs", 8)) .. S.LOGS .. "/step-*.log")
  T.println("")
  T.note("Long-running command output is collapsed. Open any step log at the end or if a step fails.")
  T.println("")
end

local function ensure_sudo()
  -- Settings captures the sudo password once and passes it through
  -- SUDO_ASKPASS / SIGNAL_SUDO_PASSWORD_FILE for every privileged child.
  if Sudo.available() then
    local passfile = os.getenv("SIGNAL_SUDO_PASSWORD_FILE")
    if Sudo.verify(passfile) then
      sudo_env_prefix = Sudo.env_prefix(passfile)
      return true
    end
    T.error("Sudo authentication failed.")
    return false
  end
  if os.execute("sudo -n true 2>/dev/null") == true then
    -- Credentials already cached; keep the timestamp warm as before.
    os.execute("(while sudo -n true 2>/dev/null; do sleep 30; done) >/dev/null 2>&1 &")
    return true
  end
  T.warn("Sudo access is needed for system packages.")
  local user = os.getenv("USER")
  if not user or user == "" then
    local _, _, out = U.run("id -un 2>/dev/null", { log = "/dev/null" })
    user = (out or ""):match("^%s*(.-)%s*$")
    if user == "" then user = "user" end
  end
  if not T.stdin_tty then
    local ok = os.execute("sudo -v")
    if ok ~= true then
      T.error("Sudo authentication failed.")
      return false
    end
    return true
  end
  for _ = 1, 3 do
    local password = T.password("Sudo password for " .. user .. ": ")
    if not password or password == "" then
      T.error("Sudo authentication cancelled.")
      return false
    end
    local passfile, err = Sudo.write_password(password)
    if not passfile then
      T.error(tostring(err))
      return false
    end
    local ok = Sudo.verify(passfile)
    if ok then
      sudo_env_prefix = Sudo.env_prefix(passfile)
      return true
    end
    Sudo.cleanup()
    T.error("Incorrect password. Try again.")
  end
  T.error("Sudo authentication failed.")
  return false
end

local function progress_info(text, tick)
  local cur, total
  for c, t in text:gmatch("%[(%d+)/(%d+)%]") do
    cur, total = tonumber(c), tonumber(t)
  end
  if cur and total and total > 0 then
    return math.min(1, cur / total), string.format("fetching %d/%d", cur, total)
  end
  local crates = 0
  for _ in text:gmatch("Compiling ") do crates = crates + 1 end
  if crates > 0 then return nil, string.format("compiling · %d crates", crates) end
  local configured = 0
  for _ in text:gmatch("Setting up ") do configured = configured + 1 end
  if configured > 0 then return nil, string.format("installing packages · %d configured", configured) end
  if text:match("installing rustup") then return nil, "installing rustup" end
  if text:match("updating Rust") then return nil, "updating Rust toolchains" end
  if text:match("Fetching sources") or text:match("would fetch") then return nil, "preparing sources" end
  return nil, nil
end

local function is_log_noise(s)
  return s:match("^%d+ upgraded,%s+%d+ newly installed") ~= nil
    or s:match("^Reading state information") ~= nil
    or s:match("^Reading package") ~= nil
    or s:match("^Building dependency tree") ~= nil
    or s:match("^Reading package lists") ~= nil
    or s:match("^dependency tree%.%.%.") ~= nil
    or s:match("^state information%.%.%.") ~= nil
    or s:match("^lists%.%.%.") ~= nil
    or s:match("^info: ") ~= nil
    or s:match("^warning: ") ~= nil
    or s:match("^The following") ~= nil
    or s:match("^Suggested packages:") ~= nil
    or s:match("^Use 'sudo apt") ~= nil
    or s:match("^Need to get") ~= nil
    or s:match("^After this operation") ~= nil
    or s:match("^Selecting previously") ~= nil
    or s:match("^Preparing to unpack") ~= nil
    or s:match("^Unpacking ") ~= nil
    or s:match("^Setting up ") ~= nil
    or s:match("^Processing triggers") ~= nil
    or s:match("^Fetched ") ~= nil
    or s:match("^Get:") ~= nil
    or s:match(" is already the newest version") ~= nil
end

local function last_summary(path)
  local lines = U.tail(path, 40)
  for i = #lines, 1, -1 do
    local s = U.strip_ansi(lines[i] or ""):match("^%s*(.-)%s*$")
    if s ~= "" and not is_log_noise(s) then
      s = s:gsub("^[✓✔]%s*", "")
      return U.truncate(s, 76)
    end
  end
  return nil
end

local function run_step(step, index, total)
  step.status = "running"
  step.summary = nil
  local started = os.time()
  os.remove(step.log_file)
  os.remove(step.status_file)
  U.spawn(step.make(step.log_file), step.log_file, step.status_file)
  write_progress({
    index = index, title = step.title, detail = step.detail,
    status = "running", progress_detail = step.detail, elapsed = 0,
  })

  local tick, drew, last_write = 0, false, -10
  local done, code = false, nil
  while true do
    done, code = U.spawn_done(step.status_file)
    if done then break end
    local elapsed = math.max(0, os.time() - started)
    local fraction, detail = nil, nil
    local sample = tick - last_write >= 4
    if T.tty or sample then
      local text = U.read(step.log_file) or ""
      fraction, detail = progress_info(text, tick)
    end
    if sample then
      write_progress({
        index = index, title = step.title, detail = step.detail,
        status = "running", fraction = fraction,
        progress_detail = detail or "", elapsed = elapsed,
      })
      last_write = tick
    end
    if T.tty then
      local bar_width = 14
      local bar = T.bar(fraction, bar_width, tick)
      local pct = fraction and string.format(" %3d%%", math.floor(fraction * 100 + 0.5)) or "     "
      local elapsed_str = T.format_duration_padded(elapsed)
      local counter = T.step_counter(index, total)
      local line = "  " .. T.accent(T.spinner(tick)) .. " " ..
        T.dim(counter) .. "  " ..
        T.bold(T.pad_step_title(step.title)) .. "  " ..
        T.dim("·  " .. elapsed_str) .. "  " .. bar .. pct
      local indent = T.step_detail_indent(index, total)
      local detail_text = U.truncate(detail or step.detail,
        math.max(8, T.content_width() - #indent))
      T.progress_block(line, indent .. T.dim(detail_text), not drew)
      drew = true
    end
    os.execute("sleep 0.12")
    tick = tick + 1
  end
  if drew and T.tty then T.clear_block() end
  local elapsed = math.max(0, os.time() - started)

  if code == 0 then
    step.status = "done"
    step.summary = last_summary(step.log_file) or "done"
    write_progress({
      index = index, title = step.title, detail = step.detail,
      status = "done", progress_detail = step.summary, elapsed = elapsed,
    })
    T.command_done(index, total, step.title, step.summary, elapsed)
    return true
  end
  step.status = "failed"
  step.summary = "failed (exit " .. tostring(code) .. ")"
  write_progress({
    index = index, title = step.title, detail = step.detail,
    status = "failed", progress_detail = step.summary, elapsed = elapsed,
  })
  T.command_failed(index, total, step.title, code, U.tail(step.log_file, 8), step.log_file)
  return false
end

local function fail_prompt(step)
  if not T.tty or ASSUME_YES then return "quit" end
  while true do
    local ans = T.prompt("Step failed — [r] retry · [l] log · [q] quit: "):lower()
    if ans == "r" or ans == "retry" then return "retry" end
    if ans == "l" or ans == "log" then T.show_log(step.title, step.log_file)
    elseif ans == "" or ans == "q" or ans == "quit" then return "quit"
    else T.note("Please enter r, l, or q.") end
  end
end

local function load_app_report()
  local text = U.read(S.CACHE .. "/install-apps-report.json")
  if not text or text == "" then return nil end
  local ok, data = pcall(function()
    return require("signal.json").decode(text)
  end)
  if ok and type(data) == "table" then return data end
  return nil
end

local function print_app_report()
  local report = load_app_report()
  if not report then return false end
  local printed = false
  if type(report.configured) == "table" and #report.configured > 0 then
    local parts = {}
    for _, entry in ipairs(report.configured) do
      local name = entry.names and entry.names[1] or entry.configured or "installed app"
      parts[#parts + 1] = entry.label .. " → " .. name
    end
    T.note((DRY and "Would configure" or "Configured") ..
      " single-option defaults: " .. table.concat(parts, ", "))
    printed = true
  end
  if type(report.missing) == "table" and #report.missing > 0 then
    if printed then T.println("") end
    T.warn("No installed application was found for these default roles:")
    for _, entry in ipairs(report.missing) do
      local recs = {}
      for _, rec in ipairs(entry.recommendations or {}) do
        recs[#recs + 1] = rec.pkg .. " (" .. rec.label .. ")"
      end
      T.bullet((entry.label or entry.id) .. " — recommended: " .. table.concat(recs, ", "))
    end
    T.note("You can install the curated picks in the Review recommended apps step of ./signal install.")
    printed = true
  end
  return printed
end

local function main()
  -- Clear stale step logs/status files from previous installer runs.
  for i = 1, 20 do
    os.remove(S.LOGS .. string.format("/step-%02d.log", i))
    os.remove(S.LOGS .. string.format("/step-%02d.status", i))
  end
  os.remove(S.CACHE .. "/install-apps-report.json")

  -- `./signal update` resolves its update check before showing anything, so the
  -- plan reflects the real state. If the checkout is behind, pull (ff-only) and
  -- re-exec the freshly updated script so the rest runs the new code rather
  -- than the stale copy already loaded in this process.
  if PULL_UPDATE then
    if DRY then
      set_check_summary("would pull upstream changes")
    elseif os.getenv("SIGNAL_UPDATE_PULLED") == "1" then
      set_check_summary(os.getenv("SIGNAL_UPDATE_CHECK_SUMMARY") or "pulled latest changes")
    else
      local ok_pull, kind, pull_message = require("signal.update")
        .update_working_copy(S.ROOT, function(line)
          local f = io.open(S.LOGS .. "/update-pull.log", "a")
          if f then
            f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(line) .. "\n")
            f:close()
          end
        end)
      if not ok_pull then
        T.error(tostring(pull_message or "Could not pull latest changes"))
        return 1
      end
      if kind == "pulled" then
        local summary = pull_message or "pulled latest changes"
        local cmd = "exec SIGNAL_UPDATE_PULLED=1 SIGNAL_UPDATE_CHECK_SUMMARY=" ..
          U.shell_quote(summary) .. " " ..
          U.shell_quote(S.ROOT .. "/signal") .. " update"
        local ok, how, code = os.execute(cmd)
        if ok then return 0 end
        if how == "signal" then return 128 + (code or 0) end
        return code or 1
      end
      set_check_summary(pull_message or "already up to date")
    end
  end

  -- Reflect the recommended-apps question in the plan: existing installs/updates
  -- reuse the saved selection and only ask about newly introduced apps.
  for _, step in ipairs(steps) do
    if step.kind == "recommended" then
      if UPDATE_MODE then
        local new_ids = require("signal.install_choices").new_app_ids()
        if #new_ids > 0 then
          step.detail = "choose newly introduced optional applications"
        else
          step.detail = "reuse the saved selection"
        end
      end
    end
  end

  write_progress({ index = 0, title = progress_heading(),
    detail = "reading installation plan", status = "preparing" })
  print_plan()
  local proceed
  if DRY then
    proceed = T.confirm("Start the dry run?", true)
  else
    proceed = T.confirm(confirm_question(), true)
  end
  if not proceed then
    T.println("  Cancelled.")
    return 0
  end
  -- Ask every question up front; the check-marked step block prints only
  -- after all questions and sudo authentication are finished.
  local recommended_ids = nil
  local pending_done = {}
  local Choices = require("signal.install_choices")
  for i, step in ipairs(steps) do
    if step.interactive and step.kind == "recommended" then
      local Rec = require("signal.recommended_apps")
      local shown_ids = nil
      if UPDATE_MODE then
        recommended_ids = Rec.load_selection()
        local new_ids = Choices.new_app_ids()
        if #new_ids > 0 then
          if T.tty and T.stdin_tty and not ASSUME_YES then
            local picked = Rec.prompt_new(T, new_ids)
            local out, seen = {}, {}
            for _, id in ipairs(recommended_ids or {}) do
              if not seen[id] then seen[id] = true; out[#out + 1] = id end
            end
            for _, id in ipairs(picked or {}) do
              if not seen[id] then seen[id] = true; out[#out + 1] = id end
            end
            recommended_ids = out
            shown_ids = new_ids
          else
            T.note("New recommended applications are available — " ..
              "choose them in Settings or run ./signal update.")
          end
        end
      else
        shown_ids = Rec.all_ids()
        recommended_ids = Rec.prompt(T)
      end
      Rec.save_selection(recommended_ids, { cache_only = DRY })
      if shown_ids and #shown_ids > 0 and not DRY then
        Choices.mark_seen(shown_ids)
      end
      step.status = "done"
      local summary = #recommended_ids == 0 and "skipped" or
        (tostring(#recommended_ids) .. " selected")
      step.summary = summary
      write_progress({
        index = i, title = step.title, detail = step.detail,
        status = "done", progress_detail = summary,
      })
      pending_done[#pending_done + 1] = {
        index = i, total = #steps, title = step.title, summary = summary,
      }
    end
  end
  if NO_BROWSER_INTEGRATION then
    INTEGRATE_BROWSERS = false
    if not DRY then Choices.set_browser_integration(false) end
    T.note("Browser integration skipped (--no-browser-integration).")
    T.println("")
  else
    local browser_integration = Choices.browser_target()
    -- Chromium-family browsers use native MPRIS/Media Session + GTK dark
    -- mode, so only Firefox needs an integration decision.
    if browser_integration then
      local saved = Choices.load().browser_integration
      local interactive = T.tty and T.stdin_tty and not ASSUME_YES
      if saved ~= nil and (UPDATE_MODE or not interactive) then
        INTEGRATE_BROWSERS = saved
      else
        INTEGRATE_BROWSERS = T.confirm("Integrate " .. browser_integration .. "?",
          saved ~= false)
        if not DRY then Choices.set_browser_integration(INTEGRATE_BROWSERS) end
      end
      if not INTEGRATE_BROWSERS then
        T.note("Browser integration skipped.")
        T.println("")
      end
    end
  end
  -- Login greeter home access: confirm the minimal ACL and any migration off
  -- the old group+chmod scheme. ReGreet reads each user's theme/wallpaper/avatar
  -- from ~/.signal-de-login-bg; without this grant the greeter falls back to the
  -- default theme. Declining is safe — the session itself is unaffected.
  if not DRY and require("signal.recommended_apps").is_selected("regreet") then
    local access = require("signal.login_access").detect()
    if access.legacy_group or access.legacy_mode or access.needs_grant then
      T.println("")
      T.note("The login screen reads your theme, wallpaper, and avatar from your home.")
      if access.legacy_group then
        REMOVE_GROUP = T.confirm("Remove _greetd from your group (recommended: yes)", true)
      end
      if access.legacy_mode then
        RESET_HOME = T.confirm("Set your home directory to 750 (recommended: yes)", true)
      end
      GRANT_ACCESS = T.confirm("Grant the login greeter access to your home(s) — " ..
        "enables the custom login screen (recommended: yes)", true)
    end
  end
  if not DRY then
    if not ensure_sudo() then return 1 end
  end

  -- One compact block of check-marked steps with no blank lines between them.
  for _, item in ipairs(pending_done) do
    T.command_done(item.index, item.total, item.title, item.summary, 0)
  end
  local started = os.time()
  for i, step in ipairs(steps) do
    if not step.interactive and step.kind ~= "check-updates" then
      while true do
        if run_step(step, i, #steps) then break end
        local action = fail_prompt(step)
        if action == "retry" then
          -- fail_prompt already leaves a blank line after the answer.
        else
          T.note("Stopped at step " .. i .. " · logs: " .. S.LOGS)
          return 1
        end
      end
    end
  end

  local elapsed = math.max(0, os.time() - started)
  T.println("")
  if print_app_report() then T.println("") end
  T.success(DRY and "Dry run complete — no changes were made." or "Signal Desktop is ready.")
  T.println("  " .. T.dim(string.format("%d steps completed in %s", #steps, T.format_duration(elapsed))))
  T.println("")
  T.println("  " .. T.bold("Next steps"))
  if DRY then
    T.bullet("No system changes were made.")
  else
    T.bullet("Log out and back in to start the rebuilt Niri compositor.")
    T.bullet("Open a new terminal window to use the rebuilt Alacritty binary.")
    T.bullet("[super] toggles overview and typing opens the Signal launcher; [super+p] opens settings.")
  end
  T.bullet("Logs are saved in " .. S.LOGS .. "/")
  T.println("")

  if T.tty and not ASSUME_YES then
    while true do
      local ans = T.prompt(string.format("view a step log (1–%d), or press [enter] to finish: ", #steps))
      if not ans or ans == "" then break end
      local n = tonumber(ans)
      if n and steps[n] then
        T.show_log(steps[n].title, steps[n].log_file)
      else
        T.note("enter a number from 1 to " .. #steps .. ", or press [enter].")
      end
    end
  end
  return 0
end

local ok_main, code_main = xpcall(main, debug.traceback)
Sudo.cleanup()
if not ok_main then
  io.stderr:write(tostring(code_main) .. "\n")
  os.exit(1)
end
os.exit(code_main or 0)
