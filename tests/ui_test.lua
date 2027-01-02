-- Headless UI smoke tests in an isolated HOME/XDG tree (no live config writes).
local H = require("harness")
local S = require("signal")
local U = require("signal.util")
local UI = require("signal.ui")

local tests = {}

tests["UI.reveal shows a no_show_all container and restores the guard"] = function()
  local events = {}
  local widget = {
    flag = true,
    set_no_show_all = function(self, value)
      self.flag = value
      events[#events + 1] = "flag:" .. tostring(value)
    end,
    show_all = function()
      events[#events + 1] = "show"
    end,
  }
  H.ok(UI.reveal(widget), "reveal returns true")
  H.eq(table.concat(events, ","), "flag:false,show,flag:true")
  H.eq(widget.flag, true, "no_show_all restored")
end

local PAGES = {
  "appearance", "applications", "accounts", "datetime", "behavior",
  "notifications", "display", "network", "bluetooth", "about",
}

local function temp_home()
  local p = io.popen("mktemp -d " .. U.shell_quote((os.getenv("TMPDIR") or "/tmp") ..
    "/signal-de-ui-test-XXXXXX") .. " 2>/dev/null")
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

tests["Settings update auth/progress/logout sections become visible when revealed"] = function()
  if not U.exists("/usr/bin/lua5.3") and not U.which("lua5.3") then return end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("DISPLAY")) then return end
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    local env_prefix = "env -u SUDO_ASKPASS -u SIGNAL_SUDO_PASSWORD_FILE " ..
      U.shell_quote("HOME=" .. tmp) .. " " ..
      U.shell_quote("XDG_CONFIG_HOME=" .. tmp .. "/.config") .. " " ..
      U.shell_quote("XDG_DATA_HOME=" .. tmp .. "/.local/share") .. " " ..
      U.shell_quote("XDG_CACHE_HOME=" .. tmp .. "/.cache") .. " " ..
      U.shell_quote("XDG_RUNTIME_DIR=" .. tmp .. "/.runtime") .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_APP_ID=org.signal.Settings.smoke.update." .. tostring(os.time())) .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_SMOKE_UPDATE_UI=1")
    local cmd = env_prefix .. " timeout 8 " ..
      U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " --smoke-headless about 2>&1"
    local ok, code, out = U.run(cmd, { log = "/dev/null" })
    if not ok then
      error(string.format("Settings update smoke failed (exit %s):\n%s",
        tostring(code), tostring(out)), 0)
    end
    H.contains(out, "smoke-update-ui: auth=true progress=true logout=true actions_hidden=true actions_shown=true detail=true detail_hidden=true progress_descriptions=3 titles_aligned=true",
      "update sections, detail, aligned step titles and step descriptions")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Settings shell prompt tiles are clickable buttons"] = function()
  if not U.exists("/usr/bin/lua5.3") and not U.which("lua5.3") then return end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("DISPLAY")) then return end
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    -- Ensure the Shell prompt card is rendered even if starship isn't on PATH.
    U.mkdir(tmp .. "/.local/bin")
    assert(U.write(tmp .. "/.local/bin/starship-sde", "#!/usr/bin/env lua5.4\nos.exit(0)\n"))
    U.run("chmod +x " .. U.shell_quote(tmp .. "/.local/bin/starship-sde"),
      { log = "/dev/null" })
    local env_prefix = "env -u SUDO_ASKPASS -u SIGNAL_SUDO_PASSWORD_FILE " ..
      U.shell_quote("HOME=" .. tmp) .. " " ..
      U.shell_quote("XDG_CONFIG_HOME=" .. tmp .. "/.config") .. " " ..
      U.shell_quote("XDG_DATA_HOME=" .. tmp .. "/.local/share") .. " " ..
      U.shell_quote("XDG_CACHE_HOME=" .. tmp .. "/.cache") .. " " ..
      U.shell_quote("XDG_RUNTIME_DIR=" .. tmp .. "/.runtime") .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_APP_ID=org.signal.Settings.smoke.prompt." ..
        tostring(os.time())) .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_SMOKE_PROMPT_UI=1")
    local cmd = env_prefix .. " timeout 8 " ..
      U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " --smoke-headless appearance 2>&1"
    local ok, code, out = U.run(cmd, { log = "/dev/null" })
    if not ok then
      error(string.format("Settings prompt smoke failed (exit %s):\n%s",
        tostring(code), tostring(out)), 0)
    end
    H.contains(out, "smoke-prompt-ui: buttons=true",
      "shell prompt tiles must be clickable buttons")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Settings profile fields stay pending until Apply and Reset/close discard them"] = function()
  if not U.exists("/usr/bin/lua5.3") and not U.which("lua5.3") then return end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("DISPLAY")) then return end
  local tmp = temp_home()
  local ok_call, err = pcall(function()
    U.mkdir(tmp .. "/stub")
    U.mkdir(tmp .. "/.local/bin")
    local function stub(name, body)
      local path = tmp .. "/stub/" .. name
      assert(U.write(path, "#!/bin/sh\n" .. body .. "\n"))
      U.run("chmod +x " .. U.shell_quote(path), { log = "/dev/null" })
    end
    stub("busctl", 'printf "%s\\n" "$*" >> "$SIGNAL_SMOKE_BUSCTL_LOG"\n' ..
      'case "$*" in *get-property*) printf \'s "Existing Value"\\n\' ;; esac\nexit 0')
    stub("pgrep", "exit 1")
    stub("pkill", "exit 1")
    stub("notify-send", "exit 0")
    local niri_stub = tmp .. "/.local/bin/niri-sde"
    assert(U.write(niri_stub, "#!/bin/sh\nexit 0\n"))
    U.run("chmod +x " .. U.shell_quote(niri_stub), { log = "/dev/null" })
    local path_env = tmp .. "/stub:" .. (os.getenv("PATH") or "/usr/bin:/bin")
    local env_prefix = "env -u SUDO_ASKPASS -u SIGNAL_SUDO_PASSWORD_FILE -u NIRI_SOCKET " ..
      U.shell_quote("HOME=" .. tmp) .. " " ..
      U.shell_quote("XDG_CONFIG_HOME=" .. tmp .. "/.config") .. " " ..
      U.shell_quote("XDG_DATA_HOME=" .. tmp .. "/.local/share") .. " " ..
      U.shell_quote("XDG_CACHE_HOME=" .. tmp .. "/.cache") .. " " ..
      U.shell_quote("XDG_RUNTIME_DIR=" .. tmp .. "/.runtime") .. " " ..
      U.shell_quote("PATH=" .. path_env) .. " " ..
      U.shell_quote("SIGNAL_SMOKE_BUSCTL_LOG=" .. tmp .. "/busctl.log") .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_APP_ID=org.signal.Settings.smoke.profile." ..
        tostring(os.time())) .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_SMOKE_PROFILE_UI=1") .. " " ..
      U.shell_quote("SIGNAL_SETTINGS_SMOKE_HOLD_MS=2200")
    local cmd = env_prefix .. " timeout 15 " ..
      U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
      " --smoke-headless accounts 2>&1"
    local ok, code, out = U.run(cmd, { log = "/dev/null" })
    if not ok then
      error(string.format("Settings profile smoke failed (exit %s):\n%s",
        tostring(code), tostring(out)), 0)
    end
    local calls = U.read(tmp .. "/busctl.log") or ""
    H.contains(calls, "SetRealName", "profile name saved automatically")
    H.contains(calls, "Signal Smoke", "new profile name sent")
    H.contains(calls, "SetEmail", "profile email saved automatically")
    H.contains(calls, "smoke@example.com", "new profile email sent")
    H.contains(out, "smoke-profile-ui: pending=true",
      "profile fields are not written to AccountsService before Apply")
    H.contains(calls, "SetLocation", "profile location applied on Apply")
    H.contains(calls, "Test Lab", "new profile location sent on Apply")
  end)
  cleanup(tmp)
  if not ok_call then error(err, 0) end
end

tests["Settings pages build headlessly without CSS/Lua errors in isolated HOME"] = function()
  if not U.exists("/usr/bin/lua5.3") and not U.which("lua5.3") then return end
  if not (os.getenv("WAYLAND_DISPLAY") or os.getenv("DISPLAY")) then return end
  local tmp = temp_home()
  local ok_all, err = pcall(function()
    local env_prefix = "env -u SUDO_ASKPASS -u SIGNAL_SUDO_PASSWORD_FILE " ..
      U.shell_quote("HOME=" .. tmp) .. " " ..
      U.shell_quote("XDG_CONFIG_HOME=" .. tmp .. "/.config") .. " " ..
      U.shell_quote("XDG_DATA_HOME=" .. tmp .. "/.local/share") .. " " ..
      U.shell_quote("XDG_CACHE_HOME=" .. tmp .. "/.cache") .. " " ..
      U.shell_quote("XDG_RUNTIME_DIR=" .. tmp .. "/.runtime")
    local seed = tostring(os.time()) .. tostring(math.random(1000, 9999))
    for _, page in ipairs(PAGES) do
      local app_id = "org.signal.Settings.test.t" .. seed .. page
      local cmd = env_prefix .. " " ..
        U.shell_quote("SIGNAL_SETTINGS_APP_ID=" .. app_id) .. " " ..
        U.shell_quote("SIGNAL_SETTINGS_SMOKE_BUTTON_UI=1") .. " timeout 8 " ..
        U.shell_quote(S.ROOT .. "/bin/signal-de-settings") ..
        " --smoke-headless " .. U.shell_quote(page) .. " 2>&1"
      local ok, code, out = U.run(cmd, { log = "/dev/null" })
      local text = out or ""
      local lower = text:lower()
      if not ok then
        error(string.format("Settings %s failed (exit %s):\n%s",
          page, tostring(code), text), 0)
      end
      if lower:find("error", 1, true) or lower:find("lgi-warning", 1, true) or
         text:find("CRITICAL", 1, true) then
        error(string.format("Settings %s emitted errors:\n%s", page, text), 0)
      end
      local buttons, misaligned =
        text:match("smoke%-button%-ui: buttons=(%d+) misaligned=(%d+)")
      if not buttons or tonumber(misaligned) ~= 0 then
        error(string.format("Settings %s buttons are not left-aligned:\n%s",
          page, text), 0)
      end
      local sections, misgrouped =
        text:match("smoke%-subsection%-ui: subsections=(%d+) misgrouped=(%d+)")
      if not sections or tonumber(misgrouped) ~= 0 then
        error(string.format("Settings %s subsections are not grouped:\n%s",
          page, text), 0)
      end
      local pickers, stretched =
        text:match("smoke%-picker%-ui: pickers=(%d+) stretched=(%d+)")
      if not pickers or tonumber(stretched) ~= 0 then
        error(string.format("Settings %s pickers are full-width:\n%s",
          page, text), 0)
      end
      local toggles, onoff_pills =
        text:match("smoke%-toggle%-ui: toggles=(%d+) onoff_pills=(%d+)")
      if not toggles or tonumber(onoff_pills) ~= 0 then
        error(string.format("Settings %s still uses On/Off button pills:\n%s",
          page, text), 0)
      end
    end
  end)
  cleanup(tmp)
  if not ok_all then error(err, 0) end
end

return tests
