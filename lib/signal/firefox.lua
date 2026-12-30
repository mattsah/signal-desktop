-- Wire Firefox ESR profiles to the generated Signal userChrome.css and enable
-- custom stylesheets. Firefox loads these at startup, so restart it after
-- theme changes.
local S = require("signal")
local U = require("signal.util")
local Features = require("signal.features")
local JSON = require("signal.json")

local M = {}

M.CSS = S.USER_CONFIG .. "/firefox/userChrome.css"
M.EXTENSION_ID = "signal-de-media-bridge@signal-de.local"
M.EXTENSION_SRC = S.ROOT .. "/config/firefox/media-bridge"
M.NATIVE_HOST = "signal-de.media_bridge"
M.HOST_BIN = S.ROOT .. "/bin/signal-de-browser-host"
M.PREFS = {
  { key = "toolkit.legacyUserProfileCustomizations.stylesheets", value = "true",
    comment = "enable userChrome.css" },
  { key = "browser.uidensity", value = "1",
    comment = "compact Firefox UI density to match Signal" },
  { key = "browser.compactmode.show", value = "true",
    comment = "keep compact density available in Customize" },
  { key = "browser.display.os-zoom-behavior", value = "0",
    comment = "ignore GNOME OS text scaling so Firefox matches Signal's pt sizes" },
  { key = "media.hardwaremediakeys.enabled", value = "false",
    comment = "use Signal's browser media bridge instead of Firefox's limited MPRIS" },
  { key = "widget.gtk.legacy-mpris.enabled", value = "false",
    comment = "disable the legacy GTK MPRIS path; Signal's bridge owns Firefox MPRIS" },
  { key = "dom.media.mediasession.enabled", value = "true",
    comment = "allow web Media Session metadata to reach Signal's media bridge" },
  { key = "extensions.autoDisableScopes", value = "0",
    comment = "enable Signal's local Firefox media bridge extension" },
  { key = "xpinstall.signatures.required", value = "false",
    comment = "allow Signal's local unsigned media bridge extension on Firefox ESR" },
}

function M.profiles()
  local out, seen = {}, {}
  local roots = {
    S.HOME .. "/.mozilla/firefox",
    S.HOME .. "/.mozilla/firefox-esr",
    S.HOME .. "/.mozilla/waterfox",
    S.HOME .. "/.librewolf",
    S.HOME .. "/.zen",
    S.HOME .. "/.floorp",
    S.HOME .. "/.mullvad/mullvadbrowser",
    S.HOME .. "/snap/firefox/common/.mozilla/firefox",
    S.HOME .. "/.var/app/org.mozilla.firefox/.mozilla/firefox",
    S.HOME .. "/.var/app/io.gitlab.librewolf-community/.librewolf",
    S.HOME .. "/.var/app/app.zen_browser.zen/.zen",
    S.HOME .. "/.var/app/one.ablaze.floorp/.floorp",
  }
  for _, root in ipairs(roots) do
    if U.exists(root) then
      local ok, _, listing = U.run("find " .. U.shell_quote(root) ..
        " -maxdepth 2 -name prefs.js -printf '%h\\n' 2>/dev/null | sort", { log = "/dev/null" })
      if ok then
        for dir in (listing or ""):gmatch("[^\n]+") do
          if dir ~= "" and not seen[dir] then
            seen[dir] = true
            out[#out + 1] = dir
          end
        end
      end
    end
  end
  return out
end

-- Keep user.js in sync without clobbering any other prefs the user added.
-- Managed Signal prefs are replaced in place when their value differs.
local function ensure_user_js(profile_dir, dry_run, log)
  local path = profile_dir .. "/user.js"
  local text = U.read(path) or ""
  local by_key = {}
  for _, pref in ipairs(M.PREFS) do by_key[pref.key] = pref end
  local lines, seen = {}, {}
  local changed = false
  if text ~= "" then
    local body = text:gsub("\n$", "")
    for line in (body .. "\n"):gmatch("(.-)\n") do
      local key = line:match('^%s*user_pref%(%s*"([^"]+)"%s*,')
      local pref = key and by_key[key]
      if pref then
        local newline = 'user_pref("' .. pref.key .. '", ' .. pref.value .. '); // ' .. pref.comment
        if line ~= newline then changed = true end
        line = newline
        seen[key] = true
      end
      lines[#lines + 1] = line
    end
  end
  for _, pref in ipairs(M.PREFS) do
    if not seen[pref.key] then
      lines[#lines + 1] = 'user_pref("' .. pref.key .. '", ' .. pref.value .. '); // ' .. pref.comment
      changed = true
    end
  end
  if not changed then return false end
  if dry_run then
    log("would update Firefox prefs in " .. path)
    return true
  end
  local content = table.concat(lines, "\n")
  if content ~= "" then content = content .. "\n" end
  local ok, err = U.write(path, content)
  if not ok then log("firefox: " .. tostring(err)); return false end
  log("updated Firefox prefs in " .. path)
  return true
end

local function native_host_dirs()
  local home = S.HOME
  local dirs = {
    { home .. "/.mozilla/native-messaging-hosts",
      U.exists(home .. "/.mozilla") or Features.available("firefox") },
    { home .. "/.librewolf/native-messaging-hosts", U.exists(home .. "/.librewolf") },
    { home .. "/.waterfox/native-messaging-hosts", U.exists(home .. "/.waterfox") },
    { home .. "/.floorp/native-messaging-hosts", U.exists(home .. "/.floorp") },
    { home .. "/.zen/native-messaging-hosts", U.exists(home .. "/.zen") },
    { home .. "/.mullvad/native-messaging-hosts", U.exists(home .. "/.mullvad") },
    { home .. "/snap/firefox/common/.mozilla/native-messaging-hosts", U.exists(home .. "/snap/firefox") },
    { home .. "/.var/app/org.mozilla.firefox/.mozilla/native-messaging-hosts",
      U.exists(home .. "/.var/app/org.mozilla.firefox") },
    { home .. "/.var/app/io.gitlab.librewolf-community/.librewolf/native-messaging-hosts",
      U.exists(home .. "/.var/app/io.gitlab.librewolf-community") },
    { home .. "/.var/app/app.zen_browser.zen/.mozilla/native-messaging-hosts",
      U.exists(home .. "/.var/app/app.zen_browser.zen") },
    { home .. "/.var/app/one.ablaze.floorp/.floorp/native-messaging-hosts",
      U.exists(home .. "/.var/app/one.ablaze.floorp") },
  }
  local out, seen = {}, {}
  for _, item in ipairs(dirs) do
    local path, enabled = item[1], item[2]
    if enabled and not seen[path] then
      seen[path] = true
      out[#out + 1] = path
    end
  end
  return out
end

local function ensure_native_host(dry_run, log)
  local manifest = JSON.encode({
    name = M.NATIVE_HOST,
    description = "Signal Firefox media bridge",
    path = M.HOST_BIN,
    type = "stdio",
    allowed_extensions = { M.EXTENSION_ID },
  }) .. "\n"
  for _, dir in ipairs(native_host_dirs()) do
    local path = dir .. "/" .. M.NATIVE_HOST .. ".json"
    if dry_run then
      log("would install Firefox media host manifest: " .. path)
    else
      U.mkdir(dir)
      local current = U.read(path)
      if current ~= manifest then
        local ok, err = U.write(path, manifest)
        if not ok then
          log("firefox: " .. tostring(err))
        else
          log("installed Firefox media host manifest: " .. path)
        end
      end
    end
  end
end

function M.sync(dry_run, log)
  log = log or function() end
  local count = 0
  for _, profile in ipairs(M.profiles()) do
    count = count + 1
    local chrome_dir = profile .. "/chrome"
    local css_link = chrome_dir .. "/userChrome.css"
    local ext_json = U.read(profile .. "/extensions.json")
    local newly_sideloaded = ext_json ~= nil and
      not ext_json:find(M.EXTENSION_ID, 1, true)
    if dry_run then
      log("would link Firefox userChrome.css in " .. profile)
      log("would link Firefox media bridge extension in " .. profile)
    else
      U.mkdir(chrome_dir)
      U.ensure_link(css_link, M.CSS, false, log)
      U.ensure_link(profile .. "/extensions/" .. M.EXTENSION_ID,
                    M.EXTENSION_SRC, false, log)
    end
    if newly_sideloaded then
      log("Firefox will register the media bridge on its next launch; " ..
        "quit and reopen Firefox once more if it does not appear yet")
    end
    ensure_user_js(profile, dry_run, log)
  end
  if count > 0 or Features.available("firefox") then
    ensure_native_host(dry_run, log)
  else
    log("Firefox not installed; skipping browser integration")
  end
  if count > 0 then
    log("Firefox profiles synced: " .. count .. " (restart Firefox to apply)")
  else
    log("Firefox profiles found: 0")
  end
  return count
end

-- Revert Signal's Firefox integration: symlinks, managed user.js prefs and
-- native messaging manifests. Unrelated user prefs/files stay intact.
function M.remove(dry_run, log)
  log = log or function() end
  local function remove_link(path, matcher)
    if not U.is_link(path) then return end
    local target = U.readlink(path) or ""
    if matcher(target) then
      if dry_run then
        log("would remove Firefox link: " .. path)
      else
        os.remove(path)
        log("removed Firefox link: " .. path)
      end
    end
  end
  for _, profile in ipairs(M.profiles()) do
    remove_link(profile .. "/chrome/userChrome.css", function(target)
      return target == M.CSS or target:find("signal%-de/firefox/userChrome%.css") ~= nil
    end)
    remove_link(profile .. "/extensions/" .. M.EXTENSION_ID, function(target)
      return target == M.EXTENSION_SRC or target:find("config/firefox/media%-bridge") ~= nil
    end)
    local path = profile .. "/user.js"
    local text = U.read(path)
    if text and text ~= "" then
      local managed = {}
      for _, pref in ipairs(M.PREFS) do managed[pref.key] = true end
      local body = text:gsub("\n$", "")
      local lines, changed = {}, false
      for line in (body .. "\n"):gmatch("(.-)\n") do
        local key = line:match('^%s*user_pref%(%s*"([^"]+)"%s*,')
        if key and managed[key] then
          changed = true
        else
          lines[#lines + 1] = line
        end
      end
      if changed then
        if dry_run then
          log("would remove Signal Firefox prefs from " .. path)
        else
          local content = table.concat(lines, "\n")
          if content ~= "" then content = content .. "\n" end
          if content == "" then
            os.remove(path)
          else
            U.write(path, content)
          end
          log("removed Signal Firefox prefs from " .. path)
        end
      end
    end
  end
  for _, dir in ipairs(native_host_dirs()) do
    local path = dir .. "/" .. M.NATIVE_HOST .. ".json"
    local text = U.read(path)
    if text and (text:find("signal-de.media_bridge", 1, true) or
        text:find(M.HOST_BIN, 1, true)) then
      if dry_run then
        log("would remove Firefox native host manifest: " .. path)
      else
        os.remove(path)
        log("removed Firefox native host manifest: " .. path)
      end
    end
  end
  return true
end

return M
