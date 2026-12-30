-- ReGreet greetd login-screen configuration (selected as a recommended app).
local S = require("signal")
local U = require("signal.util")
local Sudo = require("signal.sudo")

local M = {}

M.PACKAGES = {
  "greetd", "libgtk-4-dev", "libadwaita-1-dev", "libseccomp-dev",
  "liblcms2-dev", "gettext", "accountsservice", "glycin-loaders",
}

local function write_root(path, content, mode, owner, group)
  local tmp = S.CACHE .. "/login-manager-" .. path:gsub("[^%w]", "_")
  U.mkdir(S.CACHE)
  local ok, err = U.write(tmp, content)
  if not ok then return false, err end
  local owner_args = ""
  if owner then
    owner_args = " -o " .. U.shell_quote(owner) .. " -g " .. U.shell_quote(group or owner)
  end
  local cmd = Sudo.prefix() .. "install -Dm" .. (mode or "0644") .. owner_args ..
    " " .. U.shell_quote(tmp) .. " " .. U.shell_quote(path)
  local ok2, _, out = U.run(cmd, { log = "/dev/null" })
  os.remove(tmp)
  if not ok2 then return false, "could not install " .. path .. ": " .. U.truncate(out, 240) end
  return true
end

local function current_user()
  local user = os.getenv("USER")
  if user and user ~= "" then return user end
  local _, _, out = U.run("id -un 2>/dev/null", { log = "/dev/null" })
  user = U.trim(out or "")
  return user ~= "" and user or "user"
end

local function toml_string(value)
  return '"' .. tostring(value):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

local function signal_session_name()
  local text = U.read("/usr/share/wayland-sessions/signal-de.desktop") or ""
  local name = text:match("\nName=([^\n]+)") or text:match("^Name=([^\n]+)")
  return name and U.trim(name) or "Signal DE (Niri)"
end

local function available_session_names()
  local names = {}
  local _, _, out = U.run(
    "grep -h '^Name=' /usr/share/wayland-sessions/*.desktop /usr/share/xsessions/*.desktop 2>/dev/null || true",
    { log = "/dev/null" })
  for line in (out or ""):gmatch("[^\n]+") do
    local name = line:match("^Name=(.*)$")
    if name then names[U.trim(name)] = true end
  end
  return names
end

-- Seed ReGreet's state so a fresh install opens with Signal DE selected and
-- only asks for the password. Existing valid session choices are preserved.
local function update_regreet_state()
  local path = "/var/lib/regreet/state.toml"
  local user = current_user()
  local session = signal_session_name()
  local existing = U.read(path) or ""
  local names = available_session_names()
  names[session] = true
  local existing_entry = nil
  do
    local in_map = false
    for line in (existing .. "\n"):gmatch("(.-)\n") do
      if line:match("^%s*%[user_to_last_sess%]%s*$") then
        in_map = true
      elseif line:match("^%s*%[") then
        in_map = false
      elseif in_map then
        local escaped = user:gsub("([^%w])", "%%%1")
        local value = line:match("^%s*" .. escaped .. "%s*=%s*\"([^\"]*)\"")
        if value then existing_entry = value end
      end
    end
  end
  local keep_existing = existing_entry ~= nil and names[existing_entry] == true
  local target_session = keep_existing and existing_entry or session
  local out = {}
  local in_map, map_at = false, nil
  local saw_user, saw_entry = false, false
  local user_pattern = "^%s*" .. user:gsub("([^%w])", "%%%1") .. "%s*="
  local lines = {}
  for line in (existing .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
  if existing:sub(-1) == "\n" and #lines > 0 then lines[#lines] = nil end
  for _, line in ipairs(lines) do
    if line:match("^%s*%[user_to_last_sess%]%s*$") then
      in_map = true
      out[#out + 1] = line
      map_at = #out
    elseif line:match("^%s*%[") then
      in_map = false
      out[#out + 1] = line
    elseif line:match("^%s*last_user%s*=") and not saw_user then
      out[#out + 1] = line
      saw_user = true
    elseif in_map and line:match(user_pattern) and not saw_entry then
      if keep_existing then
        out[#out + 1] = line
      else
        out[#out + 1] = user .. " = " .. toml_string(target_session)
      end
      saw_entry = true
    else
      out[#out + 1] = line
    end
  end
  if not saw_user then table.insert(out, 1, "last_user = " .. toml_string(user)) end
  if not saw_entry then
    if map_at then
      table.insert(out, map_at + 1, user .. " = " .. toml_string(session))
    else
      if #out > 0 and out[#out] ~= "" then out[#out + 1] = "" end
      out[#out + 1] = "[user_to_last_sess]"
      out[#out + 1] = user .. " = " .. toml_string(session)
    end
  end
  local content = table.concat(out, "\n") .. "\n"
  if content == existing then return true end
  return write_root(path, content, "0664", "_greetd", "_greetd")
end

local function install_repo_file(src, dest)
  local SU = Sudo.prefix()
  local cmd = SU .. "mkdir -p " .. U.shell_quote(dest:match("^(.*)/[^/]+$")) ..
    " && " .. SU .. "ln -sfn " .. U.shell_quote(src) .. " " .. U.shell_quote(dest)
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok then return false, "could not link " .. dest .. ": " .. U.truncate(out, 240) end
  return true
end

local function ensure_greetd_user()
  -- The Debian greetd package creates _greetd. Graphical greeters need access
  -- to DRM/render devices and input.
  for _, group in ipairs({ "video", "render", "input" }) do
    local has = U.run("getent group " .. U.shell_quote(group) .. " >/dev/null 2>&1",
      { log = "/dev/null" })
    if has then
      U.run(Sudo.prefix() .. "usermod -aG " .. group .. " _greetd", { log = "/dev/null" })
    end
  end
end

local function greetd_config(command)
  return string.format([[# Generated by Signal installer
[terminal]
vt = 7

[default_session]
command = %q
user = "_greetd"
]], command)
end

local function switch_greetd()
  local SU = Sudo.prefix()
  local known = {
    "gdm.service", "gdm3.service", "greetd.service", "sddm.service",
    "lightdm.service", "lxdm.service",
  }
  for _, u in ipairs(known) do
    if u ~= "greetd.service" then
      U.run(SU .. "systemctl disable " .. U.shell_quote(u) .. " >/dev/null 2>&1",
        { log = "/dev/null" })
    end
  end
  local ok, _, out = U.run(SU .. "ln -sfn /usr/lib/systemd/system/greetd.service " ..
    "/etc/systemd/system/display-manager.service && " ..
    SU .. "systemctl daemon-reload", { log = "/dev/null" })
  if not ok then
    return false, "could not switch display-manager.service to greetd.service: " ..
      U.truncate(out, 240)
  end
  return true
end

function M.install(log, opts)
  opts = opts or {}
  if opts.dry_run then
    log("would configure ReGreet login screen (greetd)")
    return true
  end
  for _, pkg in ipairs(M.PACKAGES) do
    if not U.pkg_installed(pkg) then
      return false, "ReGreet package missing: " .. pkg
    end
  end
  local ok, err = switch_greetd()
  if not ok then return false, err end
  ensure_greetd_user()

  -- Symlink generated theme files so Settings/theme changes apply to the
  -- login screen without needing to re-run the installer with sudo.
  local ok1, err1 = install_repo_file(S.GREETD_DIR .. "/regreet.toml",
    "/etc/greetd/regreet.toml")
  if not ok1 then return false, err1 end
  local ok2, err2 = install_repo_file(S.GREETD_DIR .. "/regreet.css",
    "/etc/greetd/regreet.css")
  if not ok2 then return false, err2 end
  local ok3, err3 = install_repo_file(S.GREETD_DIR .. "/niri.kdl",
    "/etc/greetd/niri.kdl")
  if not ok3 then return false, err3 end
  local ok4, err4 = write_root("/etc/greetd/config.toml",
    greetd_config("dbus-run-session /usr/local/bin/niri-sde --config /etc/greetd/niri.kdl"))
  if not ok4 then return false, err4 end
  local SU = Sudo.prefix()
  for _, d in ipairs({ "/var/lib/regreet", "/var/log/regreet" }) do
    U.run(SU .. "install -d -o _greetd -g _greetd -m 0755 " .. U.shell_quote(d),
      { log = "/dev/null" })
  end
  local ok_state, err_state = update_regreet_state()
  if not ok_state then return false, err_state end
  log("login screen: ReGreet (greetd)")
  return true
end

return M
