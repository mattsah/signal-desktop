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
M.NATIVE_HOST = "signal_de.media_bridge"
M.LEGACY_NATIVE_HOSTS = { "signal-de.media_bridge" }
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

local PROFILE_ROOTS = {
  { family = "firefox", root = S.HOME .. "/.mozilla/firefox" },
  { family = "firefox", root = S.HOME .. "/.mozilla/firefox-esr" },
  { family = "firefox", root = S.HOME .. "/.mozilla/iceweasel" },
  { family = "firefox", root = S.HOME .. "/.mozilla/icecat" },
  { family = "waterfox", root = S.HOME .. "/.mozilla/waterfox" },
  { family = "waterfox", root = S.HOME .. "/.waterfox" },
  { family = "librewolf", root = S.HOME .. "/.librewolf" },
  { family = "zen", root = S.HOME .. "/.zen" },
  { family = "floorp", root = S.HOME .. "/.floorp" },
  { family = "mullvad", root = S.HOME .. "/.mullvadbrowser" },
  { family = "mullvad", root = S.HOME .. "/.mullvad-browser" },
  { family = "firefox", root = S.HOME .. "/snap/firefox/common/.mozilla/firefox" },
  { family = "firefox", root = S.HOME .. "/.var/app/org.mozilla.firefox/.mozilla/firefox" },
  { family = "librewolf", root = S.HOME .. "/.var/app/io.gitlab.librewolf-community/.librewolf" },
  { family = "zen", root = S.HOME .. "/.var/app/app.zen_browser.zen/.zen" },
  { family = "floorp", root = S.HOME .. "/.var/app/one.ablaze.floorp/.floorp" },
  { family = "waterfox", root = S.HOME .. "/.var/app/net.waterfox.waterfox/.waterfox" },
  { family = "mullvad", root = S.HOME .. "/.var/app/net.mullvad.MullvadBrowser/.mullvadbrowser" },
}

local function profile_entries()
  local out, seen = {}, {}
  for _, item in ipairs(PROFILE_ROOTS) do
    local root = item.root
    if U.exists(root) then
      local ok, _, listing = U.run("find " .. U.shell_quote(root) ..
        " -maxdepth 2 -name prefs.js -printf '%h\\n' 2>/dev/null | sort", { log = "/dev/null" })
      if ok then
        for dir in (listing or ""):gmatch("[^\n]+") do
          if dir ~= "" and not seen[dir] then
            seen[dir] = true
            out[#out + 1] = { path = dir, family = item.family }
          end
        end
      end
    end
  end
  return out
end

function M.profiles()
  local out = {}
  for _, entry in ipairs(profile_entries()) do out[#out + 1] = entry.path end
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

local function native_host_entries()
  local home = S.HOME
  local dirs = {
    { home .. "/.mozilla/native-messaging-hosts", "firefox",
      U.exists(home .. "/.mozilla") or Features.available("firefox") },
    { home .. "/.librewolf/native-messaging-hosts", "librewolf",
      U.exists(home .. "/.librewolf") },
    { home .. "/.waterfox/native-messaging-hosts", "waterfox",
      U.exists(home .. "/.waterfox") },
    { home .. "/.floorp/native-messaging-hosts", "floorp",
      U.exists(home .. "/.floorp") },
    { home .. "/.zen/native-messaging-hosts", "zen",
      U.exists(home .. "/.zen") },
    { home .. "/.mullvadbrowser/native-messaging-hosts", "mullvad",
      U.exists(home .. "/.mullvadbrowser") },
    { home .. "/.mullvad-browser/native-messaging-hosts", "mullvad",
      U.exists(home .. "/.mullvad-browser") },
    { home .. "/snap/firefox/common/.mozilla/native-messaging-hosts", "firefox",
      U.exists(home .. "/snap/firefox") },
    { home .. "/.var/app/org.mozilla.firefox/.mozilla/native-messaging-hosts", "firefox",
      U.exists(home .. "/.var/app/org.mozilla.firefox") },
    { home .. "/.var/app/io.gitlab.librewolf-community/.librewolf/native-messaging-hosts",
      "librewolf", U.exists(home .. "/.var/app/io.gitlab.librewolf-community") },
    { home .. "/.var/app/app.zen_browser.zen/.mozilla/native-messaging-hosts", "zen",
      U.exists(home .. "/.var/app/app.zen_browser.zen") },
    { home .. "/.var/app/one.ablaze.floorp/.floorp/native-messaging-hosts", "floorp",
      U.exists(home .. "/.var/app/one.ablaze.floorp") },
    { home .. "/.var/app/net.waterfox.waterfox/.waterfox/native-messaging-hosts", "waterfox",
      U.exists(home .. "/.var/app/net.waterfox.waterfox") },
    { home .. "/.var/app/net.mullvad.MullvadBrowser/.mullvadbrowser/native-messaging-hosts",
      "mullvad", U.exists(home .. "/.var/app/net.mullvad.MullvadBrowser") },
  }
  local out, seen = {}, {}
  for _, item in ipairs(dirs) do
    local path, family, enabled = item[1], item[2], item[3]
    if enabled and not seen[path] then
      seen[path] = true
      out[#out + 1] = { path = path, family = family }
    end
  end
  return out
end

local function native_host_dirs(family)
  local out = {}
  for _, item in ipairs(native_host_entries()) do
    if not family or item.family == family then out[#out + 1] = item.path end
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
      -- Remove the old invalid hyphenated manifest name; connectNative only
      -- accepts \w+(\.\w+)*, so Firefox never loaded that host.
      for _, legacy in ipairs(M.LEGACY_NATIVE_HOSTS) do
        local old_path = dir .. "/" .. legacy .. ".json"
        if U.exists(old_path) then
          os.remove(old_path)
          log("removed obsolete Firefox media host manifest: " .. old_path)
        end
      end
    end
  end
end

local FIREFOX_DESKTOP_TOKENS = {
  { token = "firefox", family = "firefox", name = "Firefox" },
  { token = "iceweasel", family = "firefox", name = "Iceweasel" },
  { token = "icecat", family = "firefox", name = "GNU IceCat" },
  { token = "librewolf", family = "librewolf", name = "LibreWolf" },
  { token = "waterfox", family = "waterfox", name = "Waterfox" },
  { token = "floorp", family = "floorp", name = "Floorp" },
  { token = "mullvad", family = "mullvad", name = "Mullvad Browser" },
  { token = "zen", family = "zen", name = "Zen Browser" },
}

local NATIVE_BROWSER_TOKENS = {
  "chrom", "chrome", "brave", "vivaldi", "opera", "microsoft-edge", "edge",
}

-- Classify a preferred browser desktop id. Firefox-family browsers use our
-- Gecko media bridge extension/native host; Chromium-family browsers expose
-- MPRIS/Media Session natively and need no extension or installer button.
function M.browser_kind(desktop_id)
  local id = tostring(desktop_id or ""):lower()
  if id == "" then return nil end
  for _, item in ipairs(FIREFOX_DESKTOP_TOKENS) do
    if id:find(item.token, 1, true) then
      return { kind = "firefox", family = item.family, name = item.name }
    end
  end
  for _, token in ipairs(NATIVE_BROWSER_TOKENS) do
    if id:find(token, 1, true) then return { kind = "native", name = "Chromium" } end
  end
  return nil
end

local function managed_prefs_ok(profile)
  local text = U.read(profile .. "/user.js") or ""
  local values = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local key, val = line:match('^%s*user_pref%(%s*"([^"]+)"%s*,%s*(.-)%)%s*;')
    if key then values[key] = (val or ""):match("^%s*(.-)%s*$") end
  end
  for _, pref in ipairs(M.PREFS) do
    if values[pref.key] ~= tostring(pref.value) then return false end
  end
  return true
end

local function profile_integrated(profile)
  local ext = profile .. "/extensions/" .. M.EXTENSION_ID
  local css = profile .. "/chrome/userChrome.css"
  return U.exists(ext .. "/manifest.json")
    and U.exists(css)
    and managed_prefs_ok(profile)
end

local function native_host_ok(family)
  local dirs = native_host_dirs(family)
  if #dirs == 0 then return false end
  for _, dir in ipairs(dirs) do
    local text = U.read(dir .. "/" .. M.NATIVE_HOST .. ".json")
    local path = text and text:match('"path"%s*:%s*"([^"]+)"')
    if not (text and text:find(M.NATIVE_HOST, 1, true) and path
            and path:match("signal%-de%-browser%-host$") and U.exists(path)) then
      return false
    end
  end
  return true
end

-- Check whether the preferred browser's integration is installed. Returns a
-- table describing the browser kind/family and whether an installer button is
-- needed; nil for browsers we do not recognize.
function M.integration_check(desktop_id)
  local info = M.browser_kind(desktop_id)
  if not info then return nil end
  local out = {
    kind = info.kind,
    family = info.family,
    browser_name = info.name,
    profiles = {},
    installed = false,
    needed = false,
  }
  if info.kind == "native" then
    out.installed = true
    return out
  end
  for _, entry in ipairs(profile_entries()) do
    if entry.family == info.family then out.profiles[#out.profiles + 1] = entry.path end
  end
  local missing = 0
  for _, profile in ipairs(out.profiles) do
    if not profile_integrated(profile) then missing = missing + 1 end
  end
  local host_ok = native_host_ok(info.family)
  out.missing_profiles = missing
  out.native_host = host_ok
  out.installed = #out.profiles > 0 and missing == 0 and host_ok
  out.needed = #out.profiles > 0 and not out.installed
  return out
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
  local names = { M.NATIVE_HOST }
  for _, legacy in ipairs(M.LEGACY_NATIVE_HOSTS) do names[#names + 1] = legacy end
  for _, dir in ipairs(native_host_dirs()) do
    for _, name in ipairs(names) do
      local path = dir .. "/" .. name .. ".json"
      local text = U.read(path)
      if text and (text:find(name, 1, true) or text:find(M.HOST_BIN, 1, true)) then
        if dry_run then
          log("would remove Firefox native host manifest: " .. path)
        else
          os.remove(path)
          log("removed Firefox native host manifest: " .. path)
        end
      end
    end
  end
  return true
end

return M
