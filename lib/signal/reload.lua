-- Validate configuration and hot-reload a live Signal session.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")

local M = {}

-- Keep in sync with Niri theme_fade.rs (and signal.fade constants).
local THEME_FADE_OUT_MS = 500

local function mono_seconds()
  local up = U.read("/proc/uptime")
  local sec = up and up:match("^(%d+%.%d+)")
  return sec and tonumber(sec) or 0
end

-- Prefer the user-local Niri build when present (next-login binary may be
-- newer than the packaged /usr/local/bin copy).
local function niri_bin()
  local local_bin = S.LOCAL_BIN .. "/niri-sde"
  if U.exists(local_bin) then return local_bin end
  return D.NIRI_BIN
end

function M.validate(log)
  if U.exists(niri_bin()) then
    local ok, _, out = U.run(niri_bin() .. " validate", { log = "/dev/null" })
    if not ok then
      log("niri validate failed: " .. U.truncate(out, 500))
      return false
    end
    log("niri validate: ok")
  end
  return true
end

local function niri_action(action)
  return U.run(niri_bin() .. " msg action " .. action, { log = "/dev/null" })
end

local function wait_file(path, seconds)
  local steps = math.max(1, math.floor((seconds or 1) / 0.015))
  for _ = 1, steps do
    if U.exists(path) then return true end
    os.execute("sleep 0.015")
  end
  return false
end

function M.reload(log, opts)
  opts = opts or {}
  local dry_run = opts.dry_run == true
  if dry_run then
    log("would render theme and hot-reload live desktop (if active)")
    return true
  end

  local live = os.getenv("NIRI_SOCKET") ~= nil and os.getenv("NIRI_SOCKET") ~= ""
  local fade_out = false
  local fade_started_at = 0
  local need_fade_in = false
  local function fade_in()
    if need_fade_in then
      if fade_out then
        -- Never interrupt the fade-out: wait for it to reach black before
        -- beginning the fade-in of the new desktop.
        local remaining = THEME_FADE_OUT_MS / 1000 + 0.02 -
          (mono_seconds() - fade_started_at)
        if remaining > 0 then
          os.execute(string.format("sleep %.3f", remaining))
        end
      end
      if niri_action("signal-fade-in") then log("fade in") end
      need_fade_in = false
      fade_out = false
    end
  end

  -- Full theme switches snapshot the whole desktop and fade it to black
  -- first, apply all changes behind black, then fade the new desktop back in.
  -- Fading is the default: any reload fades every output unless a caller opts
  -- out with fade=false. A hot-plug already faded to black in Niri
  -- (fade_out_for_hotplug), so it skips its own fade-out and only fades in.
  if live and opts.fade ~= false and not opts.theme_only and U.exists(niri_bin()) then
    if opts.hotplug then
      need_fade_in = true
    elseif niri_action("signal-fade-out") then
      fade_out = true
      need_fade_in = true
      fade_started_at = mono_seconds()
      log("fade out")
      os.execute("sleep 0.17")
    end
  end

  -- Snapshot Waybar before the theme render rewrites style.css. Waybar's style
  -- watcher (reload_style_on_change) reloads CSS in place without recreating
  -- its layer surface/exclusive zone, so windows never move; the snapshot
  -- crossfades smoothly from the old bar to the new one afterwards.
  local bar_fade = nil
  local function start_bar_fade()
    if not live or fade_out or opts.hotplug or opts.skip_waybar or opts.skip_waybar_fade then return end
    local p = io.popen("pgrep -x waybar 2>/dev/null")
    local waybar_pid = p and p:read("*l") or nil
    if p then p:close() end
    if not waybar_pid then return end
    local helper = U.which("signal-de-waybar-fade") or (S.ROOT .. "/bin/signal-de-waybar-fade")
    if not helper or not U.exists(helper) then return end
    if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("NIRI_SOCKET")) then return end
    local own_pid = (U.read("/proc/self/stat") or ""):match("^(%d+)") or "0"
    local token = tostring(os.time()) .. "-" .. own_pid .. "-" ..
      tostring(math.random(100000, 999999))
    local ready_file = S.CACHE .. "/waybar-fade-" .. token .. ".ready"
    local go_file = S.CACHE .. "/waybar-fade-" .. token .. ".go"
    local done_file = S.CACHE .. "/waybar-fade-" .. token .. ".done"
    local pid_file = S.CACHE .. "/waybar-fade-" .. token .. ".pid"
    for _, f in ipairs({ ready_file, go_file, done_file, pid_file }) do os.remove(f) end
    U.mkdir(S.LOGS)
    local bar_log = S.LOGS .. "/waybar-fade.log"
    local inner = "echo $$ > " .. U.shell_quote(pid_file) .. "; exec " ..
      U.shell_quote(helper) ..
      " --ready " .. U.shell_quote(ready_file) ..
      " --go " .. U.shell_quote(go_file) ..
      " --done " .. U.shell_quote(done_file)
    os.execute("setsid sh -c " .. U.shell_quote(inner) ..
      " >> " .. U.shell_quote(bar_log) .. " 2>&1 < /dev/null &")

    local function stop_helper(files)
      local pid = tonumber(((U.read(files.pid) or ""):match("%d+")))
      if pid then
        U.run("kill -TERM " .. tostring(pid) .. " >/dev/null 2>&1", { log = "/dev/null" })
      end
      for _, f in ipairs({ files.ready, files.go, files.done, files.pid }) do os.remove(f) end
    end

    if wait_file(ready_file, 0.45) then
      bar_fade = {
        ready = ready_file, go = go_file, done = done_file,
        pid = pid_file, stop = stop_helper,
      }
      log("waybar snapshot ready")
    else
      log("waybar snapshot skipped (helper starting slowly)")
      stop_helper({ ready = ready_file, go = go_file, done = done_file, pid = pid_file })
    end
  end

  local function begin_bar_fade_release()
    if not bar_fade then return end
    -- Let Waybar's file watcher pick up the freshly rendered style first.
    os.execute("sleep 0.08")
    U.write(bar_fade.go, tostring(os.time()) .. "\n")
  end

  local function finish_bar_fade()
    if not bar_fade then return end
    local finished = wait_file(bar_fade.done, 0.6)
    if not finished then
      bar_fade.stop(bar_fade)
    else
      for _, f in ipairs({ bar_fade.ready, bar_fade.go, bar_fade.done, bar_fade.pid }) do
        os.remove(f)
      end
    end
    bar_fade = nil
    log(finished and "waybar crossfaded" or "waybar fade stopped")
  end

  start_bar_fade()

  local wb_cfg_path = S.CONFIG_HOME .. "/waybar/signal-de/config.jsonc"
  local wb_cfg_before = U.read(wb_cfg_path) or ""
  local niri_theme_path = S.CONFIG_HOME .. "/niri/theme.kdl"
  local niri_cfg_path = S.CONFIG_HOME .. "/niri/config.kdl"
  local niri_outputs_path = S.CONFIG_HOME .. "/niri/outputs.kdl"
  local niri_theme_before = U.read(niri_theme_path) or ""
  local niri_cfg_before = U.read(niri_cfg_path) or ""
  local niri_outputs_before = U.read(niri_outputs_path) or ""
  local term_cfg_path = S.CONFIG_HOME .. "/alacritty/signal-de/alacritty.toml"
  local term_cfg_before = U.read(term_cfg_path) or ""
  local kitty_cfg_path = S.CONFIG_HOME .. "/kitty/signal-de-theme.conf"
  local kitty_cfg_before = U.read(kitty_cfg_path) or ""
  local render_fn = opts.render_fn or require("signal.theme").render
  local ok = pcall(render_fn)
  if not ok then
    begin_bar_fade_release(); finish_bar_fade()
    fade_in(); log("theme render failed"); return false
  end
  log("theme rendered")
  pcall(function()
    require("signal.shell_prompt").sync(function(line) log(line) end)
  end)
  -- CSS changes reload in place via reload_style_on_change, but a changed
  -- Waybar config (output set, font-size-dependent icon rise, etc.) needs a
  -- full reload. SIGUSR2's in-place config reload duplicates bars when the
  -- output set changes (stacking them until waybar segfaults), so restart the
  -- systemd-managed bar cleanly and fall back to SIGUSR2 for a manual start.
  if live and (U.read(wb_cfg_path) or "") ~= wb_cfg_before then
    if U.run("systemctl --user is-active --quiet waybar.service",
        { log = "/dev/null" }) then
      U.run("systemctl --user restart waybar.service >/dev/null 2>&1",
        { log = "/dev/null" })
      log("waybar restarted")
    else
      local p = io.popen("pgrep -x waybar 2>/dev/null")
      local wb_pid = p and p:read("*l") or nil
      if p then p:close() end
      if wb_pid and wb_pid ~= "" then
        U.run("kill -USR2 " .. wb_pid .. " >/dev/null 2>&1", { log = "/dev/null" })
        log("waybar config reloaded (SIGUSR2)")
      end
    end
  end
  if (U.read(term_cfg_path) or "") ~= term_cfg_before then
    -- Alacritty watches the main config file; touch the user wrapper so a
    -- managed import change triggers live reload without editing user content.
    U.run("touch " .. U.shell_quote(S.CONFIG_HOME .. "/alacritty/alacritty.toml") ..
      " 2>/dev/null", { log = "/dev/null" })
  end
  local niri_config_changed = (U.read(niri_theme_path) or "") ~= niri_theme_before
    or (U.read(niri_cfg_path) or "") ~= niri_cfg_before
    or (U.read(niri_outputs_path) or "") ~= niri_outputs_before
  if niri_config_changed and not M.validate(log) then
    begin_bar_fade_release(); finish_bar_fade()
    fade_in(); return false
  end

  -- Settings uses this hook to refresh its own GTK CSS and widgets from the
  -- freshly rendered theme while the fade snapshot is still fully opaque,
  -- instead of updating only after reload/fade-in has already finished.
  if opts.after_render then
    local ok_hook, err_hook = pcall(opts.after_render)
    if not ok_hook then
      log("after_render hook failed: " .. tostring(err_hook))
    end
  end

  if live and not opts.theme_only and not opts.skip_wallpaper then
    local okw, errw = require("signal.wallpaper").start(log)
    if not okw then log("wallpaper: " .. tostring(errw)) end
  end

  local cfg = S.CONFIG_HOME .. "/niri/config.kdl"
  if live and U.exists(niri_bin()) and (niri_config_changed or opts.force_niri_reload) then
    if not opts.theme_only and not fade_out and not opts.skip_transition then
      niri_action("do-screen-transition")
    end
    local ok2 = U.run(niri_bin() .. " msg action load-config-file --path " .. U.shell_quote(cfg),
                      { log = "/dev/null" })
    if ok2 then log("niri config reloaded")
    else
      os.execute("touch " .. U.shell_quote(cfg))
      log("niri config touched for auto-reload")
    end
  end

  begin_bar_fade_release()
  finish_bar_fade()

  if live then
    require("signal.idle").refresh(function(line)
      if opts.verbose or line:match("failed") or line:match("error") then
        log("idle: " .. line)
      end
    end)
  end

  if not opts.skip_mako then
    local makoctl = U.which("makoctl")
    if makoctl then
      local p2 = io.popen("pgrep -x mako 2>/dev/null")
      local mako_running = p2 and p2:read("*l") ~= nil
      if p2 then p2:close() end
      if mako_running then
        U.run(makoctl .. " reload", { log = "/dev/null" })
        log("mako reloaded")
      end
    end
  end

  -- OpenCode's "system" theme re-reads terminal colors only at startup, on a
  -- DEC mode 2031 report, or on SIGUSR2. Alacritty does not emit mode 2031
  -- notifications, so nudge only the interactive OpenCode TUI after terminal
  -- config changes. Never broadcast to every process named "opencode": the
  -- TUI spawns `opencode serve --service` (and opencode-pty) children which do
  -- not handle SIGUSR2 and would restart/interrupt the running session.
  if (U.read(term_cfg_path) or "") ~= term_cfg_before then
    -- Let Alacritty's live config reload pick up the new colors before asking
    -- the TUI to re-probe the terminal palette.
    os.execute("sleep 0.12")
    local signaled = false
    local p = io.popen("pgrep -x opencode 2>/dev/null")
    if p then
      for line in p:lines() do
        local pid = line:match("^%s*(%d+)%s*$")
        if pid then
          local cmd = (U.read("/proc/" .. pid .. "/cmdline") or ""):gsub("%z", " ")
          local is_tui = cmd ~= "" and
            not cmd:find("serve", 1, true) and
            not cmd:find("opencode%-pty", 1, true) and
            not cmd:find(" run ", 1, true) and
            not cmd:find("run ", 1, true)
          if is_tui then
            if U.run("kill -USR2 " .. pid .. " >/dev/null 2>&1", { log = "/dev/null" }) then
              signaled = true
            end
          end
        end
      end
      p:close()
    end
    if signaled then
      log("opencode TUI theme refreshed (SIGUSR2)")
      -- Keep the refreshed TUI behind the black fade snapshot rather than
      -- letting its repaint race the fade-in.
      os.execute("sleep 0.15")
    end
  end
  if (U.read(kitty_cfg_path) or "") ~= kitty_cfg_before then
    if U.run("pkill -USR1 -x kitty", { log = "/dev/null" }) then
      log("kitty terminals reloaded (SIGUSR1)")
    end
  end

  -- Keep the background snapshot fully opaque for a moment after GTK/portal
  -- settings, Niri, Waybar and portal-backed apps (Firefox, GTK windows) have
  -- received the changes. Without this settle hold, fade-in starts while some
  -- windows are still painting their old palette or resizing to the new scale.
  if need_fade_in then
    local settle
    if opts.fade_settle ~= nil then
      settle = tonumber(opts.fade_settle) or 0
    else
      settle = tonumber(os.getenv("SIGNAL_FADE_SETTLE") or "0.4") or 0.4
    end
    if settle > 0 then
      os.execute(string.format("sleep %.2f", settle))
      log(string.format("fade settle %.2fs", settle))
    end
  end

  fade_in()

  if live and not opts.silent and U.which("notify-send") then
    os.execute("notify-send 'Signal' 'Desktop reloaded' >/dev/null 2>&1 &")
  end
  if not live then log("not inside a live Signal session; configs rendered only") end
  return true
end

return M
