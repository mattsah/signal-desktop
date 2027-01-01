-- Safe operational tests: isolated temp HOME/XDG only, no live session changes.
local H = require("harness")
local S = require("signal")
local U = require("signal.util")
local Json = require("signal.json")

local tests = {}

local function temp_home()
  local p = io.popen("mktemp -d " .. U.shell_quote((os.getenv("TMPDIR") or "/tmp") ..
    "/signal-de-op-test-XXXXXX") .. " 2>/dev/null")
  local path = p and p:read("*l") or nil
  if p then p:close() end
  assert(path and path ~= "", "could not create temporary home")
  U.mkdir(path .. "/.config/signal-de")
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

local function isolated_env(home, extra)
  local pieces = {
    "env", "-u", "SUDO_ASKPASS", "-u", "SIGNAL_SUDO_PASSWORD_FILE",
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
  local cmd = isolated_env(home, extra) .. " timeout " ..
    tostring(timeout_sec or 30) .. " " .. command .. " 2>&1"
  return U.run(cmd, { log = "/dev/null" })
end

tests["theme render succeeds in fresh isolated HOME and writes standard configs"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok then
      error("theme render failed (exit " .. tostring(code) .. "):\n" .. tostring(out), 0)
    end
    local manifest = assert(U.read(tmp .. "/.config/signal-de/installed.json"))
    for _, needle in ipairs({
      "waybar/signal-de/config.jsonc",
      "niri/signal-de/autostart.kdl",
      "niri/custom/autostart.kdl",
      "waybar/style.css",
    }) do
      H.contains(manifest, needle, "installed manifest tracks " .. needle)
    end
    for _, rel in ipairs({
      ".config/signal-de/theme.conf",
      ".config/niri/config.kdl",
      ".config/niri/theme.kdl",
      ".config/niri/signal-de/layout.kdl",
      ".config/niri/signal-de/autostart.kdl",
      ".config/niri/custom/autostart.kdl",
      ".config/waybar/config.jsonc",
      ".config/waybar/style.css",
      ".config/waybar/signal-de/config.jsonc",
      ".config/waybar/signal-de/style.css",
      ".config/alacritty/alacritty.toml",
      ".config/alacritty/signal-de/alacritty.toml",
      ".config/foot/foot.ini",
      ".config/foot/signal-de/foot.ini",
      ".config/fuzzel/fuzzel.ini",
      ".config/fuzzel/signal-de/fuzzel.ini",
      ".config/mako/config",
      ".config/mako/signal-de/config",
      ".config/gtk-3.0/settings.ini",
      ".config/signal-de/flectar-theme.conf",
    }) do
      H.ok(U.exists(tmp .. "/" .. rel), "expected rendered file " .. rel)
    end
    local mako = assert(U.read(tmp .. "/.config/mako/signal-de/config"))
    H.contains(mako, "icon-path=", "Mako searches icon themes")
    H.contains(mako, ".local/share/icons/hicolor",
      "Mako resolves locally installed app icons")
    H.contains(mako, "group-by=app-name,summary",
      "Mako groups repeated app notifications")
    H.contains(mako, "on-button-right=exec signal-de-notification-actions",
      "Mako right-click runs the notification action menu helper")
    H.contains(mako, "[actionable]",
      "actionable notifications get an action marker")
    H.contains(mako, "…",
      "the action marker is an accent-colored ellipsis")
    H.contains(mako, "ignore-timeout=1",
      "normal notifications always expire after the default timeout")
    H.contains(mako, "border-color=#f05a56ff",
      "Mako border uses the accent color, not the plain border")
    H.contains(mako, "padding=15,15",
      "Mako padding is 1.5x the theme padding")
    H.contains(mako, "default-timeout=0",
      "Mako default timeout comes from notifications_timeout (until dismissed)")
    H.contains(mako, "outer-margin=0",
      "Mako outer-margin is 0; margin supplies the bottom/right gap")
    H.contains(mako, "anchor=bottom-right",
      "Mako anchors notifications bottom-right")
    -- Regression guard: an unknown Niri rule keyword makes Niri reject the
    -- whole config and silently drop all Signal theme rules. Validate the
    -- rendered config with the installed compositor when available.
    local niri = require("signal.deps").NIRI_BIN
    if U.exists(niri) then
      local v_ok, _, v_out = run_isolated(tmp,
        U.shell_quote(niri) .. " validate", nil, 15)
      H.ok(v_ok, "rendered Niri config validates:\n" .. tostring(v_out))
    end
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["config overlays preserve user edits and migrate legacy Niri files"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local cfg = tmp .. "/.config"
    U.mkdir(cfg .. "/niri")
    local function copy(rel, dst)
      assert(U.write(cfg .. "/" .. dst, assert(U.read(S.ROOT .. "/" .. rel))))
    end
    -- Stock legacy Niri files (including an older autostart without the
    -- Bluetooth daemon line) plus one customized legacy file.
    copy("config/niri/layout.kdl", "niri/layout.kdl")
    local old_autostart = assert(U.read(S.ROOT .. "/config/niri/autostart.kdl"))
      :gsub('[^\n]*signal%-de%-bluetooth[^\n]*\n', "")
    assert(U.write(cfg .. "/niri/autostart.kdl", old_autostart))
    copy("config/niri/window-rules.kdl", "niri/window-rules.kdl")
    local rules = assert(U.read(cfg .. "/niri/window-rules.kdl"))
    local custom_rule = "\n// local custom rule\nwindow-rule {\n" ..
      '    match app-id="^my-custom-app$"\n    opacity 0.5\n}\n'
    assert(U.write(cfg .. "/niri/window-rules.kdl", rules .. custom_rule))
    -- Legacy generated main configs should become user-owned wrappers.
    U.mkdir(cfg .. "/waybar")
    assert(U.write(cfg .. "/waybar/config.jsonc",
      "// Generated by signal-de-theme — old generated config.\n{\"layer\":\"top\"}\n"))
    assert(U.write(cfg .. "/waybar/style.css",
      "/* Generated by signal-de-theme — old generated style. */\n#waybar {}\n"))

    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok then
      error("overlay migration render failed (exit " .. tostring(code) .. "):\n" ..
        tostring(out), 0)
    end
    -- Stock files move to managed core; old autostart is upgraded with the new
    -- Bluetooth daemon line.
    H.ok(not U.exists(cfg .. "/niri/layout.kdl"), "legacy stock layout migrated")
    H.ok(not U.exists(cfg .. "/niri/autostart.kdl"), "legacy stock autostart migrated")
    H.ok(U.exists(cfg .. "/niri/signal-de/layout.kdl"), "managed layout core")
    H.contains(assert(U.read(cfg .. "/niri/signal-de/autostart.kdl")),
      "signal-de-bluetooth", "managed autostart includes new daemon")
    H.not_contains(assert(U.read(cfg .. "/niri/custom/autostart.kdl")),
      "signal-de-bluetooth", "user overlay is separate from managed autostart")
    -- Customized legacy file is preserved as the overlay; managed core for that
    -- section is paused to avoid duplicate Niri rules/binds.
    H.ok(not U.exists(cfg .. "/niri/window-rules.kdl"),
      "legacy customized file moved to custom overlay")
    H.contains(assert(U.read(cfg .. "/niri/custom/window-rules.kdl")),
      "my-custom-app", "custom Niri rule preserved")
    H.contains(assert(U.read(cfg .. "/niri/signal-de/window-rules.kdl")),
      "Signal managed core disabled", "managed core paused for customized section")
    -- Generated main configs became user wrappers.
    H.contains(assert(U.read(cfg .. "/waybar/config.jsonc")),
      '"include"', "Waybar user wrapper includes managed core")
    H.contains(assert(U.read(cfg .. "/waybar/style.css")),
      '@import url("signal-de/style.css")', "Waybar CSS imports managed theme")
    -- User overlays survive a subsequent render; managed core remains updated.
    local user_prompt = "\n// user overlay marker\n"
    assert(U.write(cfg .. "/niri/custom/autostart.kdl",
      assert(U.read(cfg .. "/niri/custom/autostart.kdl")) .. user_prompt))
    assert(U.write(cfg .. "/waybar/style.css",
      assert(U.read(cfg .. "/waybar/style.css")) .. "\n/* user style marker */\n"))
    assert(U.write(cfg .. "/alacritty/alacritty.toml",
      assert(U.read(cfg .. "/alacritty/alacritty.toml")) .. "\n# user alacritty marker\n"))
    local ok2, code2, out2 = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok2 then
      error("overlay preserve render failed (exit " .. tostring(code2) .. "):\n" ..
        tostring(out2), 0)
    end
    H.contains(assert(U.read(cfg .. "/niri/custom/autostart.kdl")),
      "user overlay marker", "Niri overlay preserved")
    H.contains(assert(U.read(cfg .. "/waybar/style.css")),
      "user style marker", "Waybar style overlay preserved")
    H.contains(assert(U.read(cfg .. "/alacritty/alacritty.toml")),
      "user alacritty marker", "Alacritty wrapper preserved")
    H.ok(U.exists(cfg .. "/waybar/signal-de/style.css"), "managed style still present")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["theme render generates Manuscript palette and editor schemes"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    U.mkdir(tmp .. "/.local/bin")
    assert(U.write(tmp .. "/.local/bin/manuscript", "#!/bin/sh\nexit 0\n"))
    assert(U.write(tmp .. "/.local/bin/firefox", "#!/bin/sh\nexit 0\n"))
    U.run("chmod +x " .. U.shell_quote(tmp .. "/.local/bin/manuscript") ..
      " " .. U.shell_quote(tmp .. "/.local/bin/firefox"),
      { log = "/dev/null" })
    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok then
      error("theme render failed (exit " .. tostring(code) .. "):\n" ..
        tostring(out), 0)
    end
    local palette = assert(U.read(tmp .. "/.config/signal-de/manuscript-theme.conf"))
    H.contains(palette, "mode=", "palette mode")
    H.contains(palette, "dark_h1=", "dark markdown heading")
    H.contains(palette, "light_h1=", "light markdown heading")
    H.contains(palette, "dark_inline_code_bg=", "inline code background")
    H.not_contains(palette, "{{", "no unresolved palette placeholders")
    local dark = assert(U.read(tmp ..
      "/.config/signal-de/gtksourceview/signal-dark.xml"))
    local light = assert(U.read(tmp ..
      "/.config/signal-de/gtksourceview/signal-light.xml"))
    H.contains(dark, 'id="signal-dark"', "dark sourceview scheme")
    H.contains(light, 'id="signal-light"', "light sourceview scheme")
    local chrome = assert(U.read(tmp ..
      "/.config/signal-de/firefox/userChrome.css"))
    H.contains(chrome, "Generated by signal-de-theme",
      "optional Firefox theme generated when Firefox is detected")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["unified user PATH is rendered for shells and systemd environment"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok then
      error("theme render failed (exit " .. tostring(code) .. "):\n" ..
        tostring(out), 0)
    end
    -- PATH setup is session integration, not a theme render output.
    H.ok(not U.exists(tmp ..
      "/.config/environment.d/20-signal-de-path.conf"),
      "theme render does not write the session PATH file")
    local ok_i, code_i, out_i = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/signal") .. " install --yes --skip-niri",
      { "SIGNAL_DRY_RUN=1", "SIGNAL_YES=1" }, 45)
    if not ok_i then
      error("installer dry-run failed (exit " .. tostring(code_i) .. "):\n" ..
        tostring(out_i), 0)
    end
    local hooks = assert(U.read(tmp .. "/.cache/signal-de/logs/step-07.log"))
    H.contains(hooks, "would update systemd user environment",
      "session install plans the systemd user PATH file")
    local env = {
      "HOME=" .. tmp,
      "LUA_PATH=" .. S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;",
      "XDG_CONFIG_HOME=" .. tmp .. "/.config",
    }
    local script = [[
      local H = require("signal.shell_prompt")
      print("sh=" .. H.shell_path_block())
      print("fish=" .. H.fish_path_block())
      print("env=" .. H.environment_path_conf())
    ]]
    local ok_s, _, shell_out = run_isolated(tmp,
      "lua5.4 -e " .. U.shell_quote(script), env, 10)
    if not ok_s then error("shell path render failed:\n" .. tostring(shell_out), 0) end
    H.contains(shell_out, "PATH=\"$HOME/.local/bin:$PATH\"",
      "POSIX shell prepends ~/.local/bin")
    H.contains(shell_out, "PATH=\"$HOME/.cargo/bin:$PATH\"",
      "POSIX shell prepends ~/.cargo/bin")
    H.contains(shell_out, "set -gx PATH \"$HOME/.local/bin\" $PATH",
      "fish prepends ~/.local/bin")
    H.contains(shell_out, "set -gx PATH \"$HOME/.cargo/bin\" $PATH",
      "fish prepends ~/.cargo/bin")
    H.ok(shell_out:find("$HOME/.local/bin", 1, true) <
      shell_out:find("$HOME/.cargo/bin", 1, true),
      "shared list keeps .local/bin before .cargo/bin")
    local env_tmp = tmp .. "/env-sync"
    U.mkdir(env_tmp .. "/.config")
    local script2 = [[
      local H = require("signal.shell_prompt")
      assert(H.sync_environment(function() end, {}))
      print("env_ok=" .. tostring(io.open(os.getenv("XDG_CONFIG_HOME") .. "/environment.d/20-signal-de-path.conf") ~= nil))
    ]]
    local ok_e, _, env_out = run_isolated(tmp,
      "lua5.4 -e " .. U.shell_quote(script2),
      { "HOME=" .. env_tmp,
        "LUA_PATH=" .. S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;",
        "XDG_CONFIG_HOME=" .. env_tmp .. "/.config" }, 10)
    if not ok_e then error("env sync failed:\n" .. tostring(env_out), 0) end
    H.contains(env_out, "env_ok=true", "sync_environment writes the PATH file")
    local env_conf = assert(U.read(env_tmp ..
      "/.config/environment.d/20-signal-de-path.conf"))
    H.contains(env_conf, "PATH=${HOME}/.local/bin:${HOME}/.cargo/bin:",
      "systemd environment prepends .local/bin then .cargo/bin")
    H.contains(env_conf, "${PATH:-/usr/local/bin:/usr/bin:/bin}",
      "systemd environment falls back to standard system PATH")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Showtime resize shim keeps layout size without compositor fighting"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/bin/signal-de-theme") .. " --no-reload", nil, 20)
    if not ok then
      error("theme render failed (exit " .. tostring(code) .. "):\n" ..
        tostring(out), 0)
    end
    local rules = assert(U.read(tmp ..
      "/.config/niri/signal-de/window-rules.kdl"))
    H.not_contains(rules, "ignore-client-resize",
      "managed Niri config avoids unsupported resize keywords")
    local patch = assert(U.read(S.ROOT ..
      "/patches/niri-26.04-opacity-fade.patch"))
    H.not_contains(patch, "ignore_client_resize",
      "compositor resize-fight hack removed from Niri patch")
    local shim = assert(U.read(S.ROOT .. "/config/showtime/no-resize.c"))
    H.contains(shim, "g_object_set_property",
      "Showtime shim intercepts GTK property changes")
    H.contains(shim, '"default-width"', "Showtime shim blocks width changes")
    H.contains(shim, '"default-height"', "Showtime shim blocks height changes")
    H.contains(shim, "unsetenv(\"LD_PRELOAD\")",
      "Showtime shim does not leak into child processes")
    H.not_contains(shim, "gtk_widget_get_mapped",
      "Showtime shim blocks pre-map fit-to-video resizes too")
    local cli = assert(U.read(S.ROOT .. "/lib/cli/showtime.lua"))
    H.contains(cli, "showtime-no-resize.so", "Showtime launcher preloads shim")
    H.contains(cli, 'LD_PRELOAD=', "Showtime launcher sets LD_PRELOAD")
    local Showtime = require("cli.showtime")
    local cmd = Showtime.command({ "--new-window", "/tmp/a b.mp4" }, {
      real = "/usr/bin/showtime",
      lib = S.ROOT .. "/bin/signal-de-showtime",
      preload = "",
    })
    H.contains(cmd, "exec env LD_PRELOAD=",
      "Showtime launcher execs env with preload (not env exec)")
    H.contains(cmd, "'/tmp/a b.mp4'", "Showtime launcher quotes file arguments")
    local fallback = Showtime.command({ "--new-window" }, {
      real = "/usr/bin/showtime",
      lib = "/nonexistent/showtime-no-resize.so",
    })
    H.contains(fallback, "exec '/usr/bin/showtime' '--new-window'",
      "Showtime launcher falls back cleanly without the shim")
    local session = assert(U.read(S.ROOT .. "/lib/signal/session.lua"))
    H.contains(session, "Showtime resize shim",
      "session install builds Showtime resize shim")
    H.contains(session, "S.LOCAL_BIN .. \"/showtime\"",
      "session installs Showtime launcher")
    local desktop = assert(U.read(S.ROOT ..
      "/config/applications/org.gnome.Showtime.desktop"))
    H.contains(desktop, "Exec=showtime --new-window %U",
      "Showtime desktop entry routes file opens through PATH")
    H.contains(desktop, "Exec=showtime --new-window",
      "Showtime desktop action routes new windows through PATH")
    H.contains(session, "org.gnome.Showtime.desktop",
      "session installs the Showtime desktop override")
    local dry_log = tmp .. "/shim-install.log"
    assert(U.write(dry_log, ""))
    local ok_d, code_d, out_d = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/signal") .. " install --yes --skip-niri",
      { "SIGNAL_DRY_RUN=1", "SIGNAL_YES=1" }, 45)
    if not ok_d then
      error("installer dry-run failed (exit " .. tostring(code_d) .. "):\n" ..
        tostring(out_d), 0)
    end
    local hooks_log = assert(U.read(tmp ..
      "/.cache/signal-de/logs/step-07.log"))
    H.contains(hooks_log, "would build Showtime resize shim",
      "installer dry-run plans Showtime shim build")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["uninstaller dry-run plans cleanup without touching user configs"] = function()
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    assert(U.write(tmp .. "/.config/signal-de/theme.conf", "theme_mode=manual\n"))
    U.mkdir(tmp .. "/.config/niri/custom")
    assert(U.write(tmp .. "/.config/niri/custom/autostart.kdl",
      "// user marker\n"))
    local ok, code, out = run_isolated(tmp,
      U.shell_quote(S.ROOT .. "/signal") .. " remove --dry-run --yes", nil, 25)
    if not ok then
      error("uninstaller dry-run failed (exit " .. tostring(code) .. "):\n" ..
        tostring(out), 0)
    end
    H.contains(out, "Uninstall plan", "dry-run plan shown")
    H.contains(out, "Dry run complete", "dry-run completion")
    H.contains(out, "User wallpapers, accounts", "preservation note")
    H.ok(U.exists(tmp .. "/.config/signal-de/theme.conf"),
      "dry-run must preserve user config")
    H.contains(assert(U.read(tmp .. "/.config/niri/custom/autostart.kdl")),
      "user marker", "dry-run must preserve user overlay")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["installer dry-run is safe and detects fresh vs existing update mode"] = function()
  local fresh, existing = temp_home(), temp_home()
  local ok_call, err = pcall(function()
    -- Seed an existing install with saved choices.
    local default_theme = assert(U.read(S.THEME_DEFAULT))
    U.write(existing .. "/.config/signal-de/theme.conf", default_theme)
    local Rec = require("signal.recommended_apps")
    local all_ids = Rec.all_ids()
    U.write(existing .. "/.config/signal-de/recommended-apps.json",
      Json.encode({ selected = all_ids }) .. "\n")
    U.write(existing .. "/.config/signal-de/install-choices.json",
      Json.encode({ seen_apps = all_ids, browser_integration = true }) .. "\n")

    local extra = { "SIGNAL_DRY_RUN=1", "SIGNAL_YES=1" }
    local install_cmd = U.shell_quote(S.ROOT .. "/signal") .. " install --yes --skip-niri"
    local ok_f, code_f, out_f = run_isolated(fresh, install_cmd, extra, 45)
    if not ok_f then
      error("fresh installer dry-run failed (exit " .. tostring(code_f) .. "):\n" ..
        tostring(out_f), 0)
    end
    H.contains(out_f, "Dry run complete", "fresh dry-run completion")
    H.contains(out_f, "One preferred app per role", "fresh install selection prompt")
    local download_log = assert(U.read(fresh ..
      "/.cache/signal-de/logs/step-02.log"))
    H.contains(download_log, "would clone/update Wallz wallpaper collection",
      "fresh dry run clones Wallz collection")
    local themes_log = assert(U.read(fresh ..
      "/.cache/signal-de/logs/step-06.log"))
    H.contains(themes_log, "would install 3 random wallpapers from the Wallz collection",
      "fresh dry run bootstraps three Wallz wallpapers")
    H.contains(themes_log, "would generate preview thumbnails for the Wallz collection",
      "fresh dry run pre-generates Wallz preview thumbnails")
    H.contains(out_f, "scientific calculator", "calculator recommended app listed")
    for _, title in ipairs({
      "Review recommended apps", "Download dependencies", "Bootstrap toolchain",
      "Install packages", "Build components",
      "Generate theme and caches", "Configure session", "Reload desktop",
    }) do
      H.contains(out_f, title, "installation plan includes " .. title)
    end
    for _, old_title in ipairs({
      "Dependency sources", "Debian packages", "Niri compositor",
      "XWayland satellite", "Alacritty terminal", "Icon themes",
    }) do
      H.not_contains(out_f, old_title, "plan omits granular step " .. old_title)
    end
    H.contains(out_f, "8 steps completed", "consolidated step count")

    local ok_e, code_e, out_e = run_isolated(existing, install_cmd, extra, 45)
    if not ok_e then
      error("existing installer dry-run failed (exit " .. tostring(code_e) .. "):\n" ..
        tostring(out_e), 0)
    end
    H.contains(out_e, "Dry run complete", "existing dry-run completion")
    H.contains(out_e, tostring(#all_ids) .. " selected", "existing saved selection reused")
    H.not_contains(out_e, "One preferred app per role",
      "existing install must not re-prompt the full recommended-app catalog")
    H.contains(out_e, "would rebuild the current working copy",
      "plain existing reinstall describes working-copy rebuild")
    local ok_u, code_u, out_u = run_isolated(existing,
      U.shell_quote(S.ROOT .. "/signal") .. " update --yes --skip-niri", extra, 45)
    if not ok_u then
      error("update dry-run failed (exit " .. tostring(code_u) .. "):\n" ..
        tostring(out_u), 0)
    end
    H.contains(out_u, "pull upstream changes",
      "--update dry-run plans the upstream pull")
    H.contains(out_u, "Check for updates",
      "--update plan shows the resolved update check")
    H.contains(out_u, "9 steps completed", "update dry-run keeps step block")
    local update_log = assert(U.read(existing ..
      "/.cache/signal-de/logs/step-07.log"))
    H.contains(update_log, "cache cleanup:",
      "update dry run includes stale cache cleanup")
  end)
  cleanup(fresh)
  cleanup(existing)
  if not ok_call then error(err, 0) end
end

return tests
