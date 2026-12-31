-- Default applications: short role names backed by installed .desktop entries.
-- Roles are discovered from standard Categories/MimeType tokens; MIME-backed
-- roles read/write standard XDG defaults (mimeapps.list via xdg-mime), while
-- Terminal (which has no XDG default key) lives in ~/.config/signal-de/apps.conf.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.CONF = S.CONFIG_HOME .. "/signal-de/apps.conf"

local function set_of(raw)
  local set = {}
  for item in tostring(raw or ""):gmatch("[^;]+") do
    item = item:match("^%s*(.-)%s*$")
    if item ~= "" then set[item] = true end
  end
  return set
end

local TERMINAL_EXCLUDE = {
  ["footclient.desktop"] = true,
  ["foot-server.desktop"] = true,
  ["org.gnome.Terminal.Preferences.desktop"] = true,
}

local ROLES = {
  {
    id = "terminal", label = "Terminal",
    conf_key = "terminal",
    preferred = {
      -- Pinned Signal terminal first, then GNOME/GTK terminals, then common
      -- Wayland/GTK/X11 options (the chosen terminal wraps Terminal=true apps).
      "signal-de-alacritty.desktop",
      "Alacritty.desktop",
      "org.gnome.Console.desktop",
      "org.gnome.Terminal.desktop",
      "org.gnome.Ptyxis.desktop",
      "kitty.desktop",
      "foot.desktop",
      "org.wezfurlong.wezterm.desktop",
      "wezterm.desktop",
      "terminator.desktop",
      "org.kde.konsole.desktop",
      "konsole.desktop",
      "debian-xterm.desktop",
    },
    match = function(e)
      return e.categories.TerminalEmulator == true
        and not TERMINAL_EXCLUDE[e.id]
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "browser", label = "Browser",
    mimes = {
      "x-scheme-handler/http", "x-scheme-handler/https",
      "text/html", "application/xhtml+xml",
    },
    preferred = {
      "firefox-esr.desktop",
      "firefox.desktop",
      "iceweasel.desktop",
      "icecat.desktop",
      "org.gnome.Epiphany.desktop",
      "epiphany.desktop",
      "chromium.desktop",
      "chromium-browser.desktop",
      "google-chrome.desktop",
      "google-chrome-stable.desktop",
      "brave-browser.desktop",
      "brave.desktop",
      "vivaldi-stable.desktop",
      "vivaldi.desktop",
      "opera.desktop",
      "microsoft-edge.desktop",
      "microsoft-edge-stable.desktop",
    },
    match = function(e)
      return e.categories.WebBrowser == true and not e.id:match("^signal%-")
    end,
  },
  {
    id = "files", label = "Files",
    mimes = { "inode/directory" },
    preferred = {
      "org.gnome.Nautilus.desktop",
      "nemo.desktop",
      "caja.desktop",
      "thunar.desktop",
      "org.xfce.thunar.desktop",
      "pcmanfm.desktop",
      "pcmanfm-qt.desktop",
      "dolphin.desktop",
      "org.kde.dolphin.desktop",
    },
    match = function(e)
      return e.categories.FileManager == true and not e.id:match("^signal%-")
    end,
  },
  {
    id = "calculator", label = "Calculator",
    conf_key = "calculator",
    preferred = {
      "org.gnome.Calculator.desktop",
      "gnome-calculator.desktop",
      "org.kde.kcalc.desktop",
      "kcalc.desktop",
      "qalculate-gtk.desktop",
      "galculator.desktop",
      "mate-calc.desktop",
      "speedcrunch.desktop",
    },
    match = function(e)
      return e.categories.Calculator == true and not e.id:match("^signal%-")
    end,
  },
  {
    id = "editor", label = "Text editor",
    mimes = { "text/plain" },
    preferred = {
      "org.gnome.TextEditor.desktop",
      "org.xfce.mousepad.desktop",
      "mousepad.desktop",
      "org.gnome.gedit.desktop",
      "gedit.desktop",
      "pluma.desktop",
      "geany.desktop",
      "org.kde.kate.desktop",
      "kate.desktop",
      "code.desktop",
      "code-oss.desktop",
      "codium.desktop",
      "dev.zed.Zed.desktop",
      "io.github.pixdevsapps.Stet.desktop",
      "proza.desktop",
      "micro.desktop",
      "nvim.desktop",
      "vim.desktop",
      "lvim.desktop",
    },
    match = function(e)
      if e.id:match("^signal%-") then return false end
      if e.mimes["text/plain"] == true then return true end
      return e.categories.TextEditor == true
        and e.mimes["text/markdown"] ~= true
        and e.mimes["text/x-markdown"] ~= true
    end,
  },
  {
    id = "markdown", label = "Markdown editor",
    mimes = { "text/markdown", "text/x-markdown" },
    preferred = {
      "io.gitlab.ilshat_apps.manuscript.desktop",
      "org.gnome.gitlab.somas.Apostrophe.desktop",
      "marktext.desktop",
      "io.github.marktext.marktext.desktop",
      "md.obsidian.Obsidian.desktop",
      "ghostwriter.desktop",
    },
    match = function(e)
      if e.id:match("^signal%-") then return false end
      if e.mimes["text/markdown"] == true or e.mimes["text/x-markdown"] == true then
        return true
      end
      local hay = ((e.generic or "") .. " " .. (e.comment or "") .. " "
        .. (e.keywords or "")):lower()
      return e.categories.TextEditor == true and hay:find("markdown", 1, true) ~= nil
    end,
  },
  {
    id = "mail", label = "Mail",
    mimes = { "x-scheme-handler/mailto", "message/rfc822" },
    preferred = {
      "com.flectar.mail.desktop",
      "org.gnome.Geary.desktop",
      "geary.desktop",
      "thunderbird.desktop",
      "thunderbird-esr.desktop",
    },
    match = function(e)
      return (e.categories.EmailClient == true or e.categories.Email == true
        or e.mimes["x-scheme-handler/mailto"] == true)
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "calendar", label = "Calendar",
    mimes = { "text/calendar" },
    preferred = {
      "com.flectar.mail.calendar.desktop",
      "org.gnome.Calendar.desktop",
      "gnome-calendar.desktop",
      "org.gnome.Evolution.desktop",
      "evolution.desktop",
      "thunderbird.desktop",
      "thunderbird-esr.desktop",
      "org.kde.korganizer.desktop",
    },
    match = function(e)
      return (e.categories.Calendar == true
        or e.mimes["text/calendar"] == true)
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "contacts", label = "Contacts",
    mimes = { "text/vcard", "text/x-vcard" },
    preferred = {
      "com.flectar.mail.contacts.desktop",
      "org.gnome.Contacts.desktop",
      "gnome-contacts.desktop",
      "org.kde.kaddressbook.desktop",
      "org.gnome.Evolution.desktop",
      "evolution.desktop",
      "thunderbird.desktop",
      "thunderbird-esr.desktop",
    },
    match = function(e)
      return (e.categories.ContactManagement == true
        or e.categories.Contacts == true
        or e.mimes["text/vcard"] == true
        or e.mimes["text/x-vcard"] == true)
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "images", label = "Image viewer",
    mimes = { "image/png", "image/jpeg", "image/gif", "image/webp" },
    preferred = {
      "org.gnome.Loupe.desktop",
      "org.gnome.eog.desktop",
      "eog.desktop",
      "org.gnome.gThumb.desktop",
      "gthumb.desktop",
      "org.gnome.Shotwell-Viewer.desktop",
      "org.gnome.Shotwell.desktop",
      "org.xfce.ristretto.desktop",
      "ristretto.desktop",
      "nomacs.desktop",
      "qimgv.desktop",
      "imv.desktop",
      "feh.desktop",
    },
    match = function(e)
      return e.categories.Viewer == true
        and (e.mimes["image/png"] == true or e.mimes["image/jpeg"] == true)
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "music", label = "Music player",
    mimes = { "audio/mpeg", "audio/flac", "audio/ogg" },
    preferred = {
      "io.bassi.Amberol.desktop",
      "io.github.celluloid_player.Celluloid.desktop",
      "org.gnome.Rhythmbox3.desktop",
      "org.gnome.Music.desktop",
      "org.gnome.Lollypop.desktop",
      "lollypop.desktop",
      "audacious.desktop",
      "vlc.desktop",
      "org.kde.elisa.desktop",
      "elisa.desktop",
    },
    match = function(e)
      return e.categories.Player == true
        and (e.mimes["audio/mpeg"] == true or e.categories.Audio == true)
        and not e.id:match("^signal%-")
    end,
  },
  {
    id = "video", label = "Video player",
    mimes = { "video/mp4", "video/x-matroska", "video/webm", "video/x-msvideo" },
    preferred = {
      "org.gnome.Showtime.desktop",
      "io.github.celluloid_player.Celluloid.desktop",
      "org.gnome.Totem.desktop",
      "vlc.desktop",
      "mpv.desktop",
      "org.kde.haruna.desktop",
      "haruna.desktop",
    },
    match = function(e)
      return e.categories.Player == true
        and (e.mimes["video/mp4"] == true or e.mimes["video/x-matroska"] == true)
        and not e.id:match("^signal%-")
    end,
  },
}

-- Curated recommended packages per role (best-in-class, GTK4/Rust preferred).
-- Used only for installer/configure warnings; optional installation lives in
-- signal.recommended_apps and the installer's Recommended applications step.
M.RECOMMENDATIONS = {
  terminal = { { pkg = "alacritty", label = "Alacritty (Rust, core)" } },
  browser = { { pkg = "firefox-esr", label = "Firefox ESR" } },
  files = { { pkg = "nautilus", label = "Nautilus (GTK4)" } },
  calculator = { { pkg = "gnome-calculator", label = "GNOME Calculator (GTK4)" } },
  editor = { { pkg = "gnome-text-editor", label = "GNOME Text Editor (GTK4)" } },
  markdown = { { pkg = "manuscript", label = "Manuscript (Rust, Markdown)" } },
  mail = { { pkg = "flectar-mail", label = "Flectar Mail (Rust)" } },
  calendar = { { pkg = "flectar-mail", label = "Flectar Mail (Rust)" } },
  contacts = { { pkg = "flectar-mail", label = "Flectar Mail (Rust)" } },
  images = { { pkg = "loupe", label = "Loupe (GTK4, Rust)" } },
  video = { { pkg = "showtime", label = "Showtime (GTK4)" } },
  music = { { pkg = "amberol", label = "Amberol (GTK4, Rust)" } },
}

local ROLE_BY_ID = {}
for _, role in ipairs(ROLES) do ROLE_BY_ID[role.id] = role end

function M.roles()
  return ROLES
end

-- Desktop entry ID preferred for a role when no explicit mimeapps.list default
-- is configured (first installed candidate in the role's preferred order).
function M.preferred_id(role_id)
  local def = ROLE_BY_ID[role_id]
  if not def or not def.preferred then return nil end
  for _, id in ipairs(def.preferred) do
    if M.find(id) then return id end
  end
  return nil
end

function M.role(id)
  return ROLE_BY_ID[id]
end

-- ---------------------------------------------------------------------------
-- Desktop entry discovery
-- ---------------------------------------------------------------------------

local function application_dirs()
  local dirs = {}
  local seen = {}
  local function add(dir)
    if dir and dir ~= "" and not seen[dir] then
      seen[dir] = true
      dirs[#dirs + 1] = dir
    end
  end
  local xdg_home = os.getenv("XDG_DATA_HOME")
  if xdg_home and xdg_home ~= "" then
    add(xdg_home .. "/applications")
  else
    add(S.HOME .. "/.local/share/applications")
  end
  for part in (os.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"):gmatch("[^:]+") do
    add(part .. "/applications")
  end
  return dirs
end

local function read_entry(path, id)
  local text = U.read(path)
  if not text then return nil end
  local kv = {}
  local in_main = false
  local seen_main = false
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^%[") then
      if seen_main then break end
      in_main = (line:match("^%[(.-)%]%s*$") == "Desktop Entry")
      if in_main then seen_main = true end
    elseif in_main then
      local k, v = line:match("^([%w%-]+)%s*=%s*(.-)%s*$")
      if k and kv[k] == nil then kv[k] = v end
    end
  end
  if (kv.Type or "Application") ~= "Application" then return nil end
  if kv.Hidden == "true" or not kv.Name or kv.Name == "" then return nil end
  local e = {
    id = id,
    path = path,
    name = kv.Name,
    generic = kv.GenericName or "",
    comment = kv.Comment or "",
    keywords = kv.Keywords or "",
    exec = kv.Exec or "",
    path_cwd = kv.Path or "",
    icon = kv.Icon or "",
    terminal = kv.Terminal == "true",
    no_display = kv.NoDisplay == "true",
    categories = set_of(kv.Categories),
    mimes = set_of(kv.MimeType),
  }
  if e.exec == "" then return nil end
  return e
end

local function fnv_hash(s)
  local h = 2166136261
  for i = 1, #s do
    h = ((h ~ s:byte(i)) * 16777619) & 0xffffffff
  end
  return string.format("%08x", h)
end

local function load_entries_cache(hash)
  local path = S.CACHE .. "/apps-entries.cache"
  local text = U.read(path)
  if not text then return nil end
  local header, body = text:match("^v1:([^\n]+)\n(.*)$")
  if header ~= hash then return nil end
  local Json = require("signal.json")
  local ok, decoded = pcall(Json.decode, body)
  if not ok or type(decoded) ~= "table" or type(decoded.list) ~= "table" then
    return nil
  end
  local by_id = {}
  for _, e in ipairs(decoded.list) do
    if type(e) == "table" and e.id then by_id[e.id] = e end
  end
  return { list = decoded.list, by_id = by_id }
end

local function save_entries_cache(hash, entries)
  local ok, body = pcall(function()
    return require("signal.json").encode({ list = entries.list })
  end)
  if not ok or not body then return end
  U.mkdir(S.CACHE)
  local path = S.CACHE .. "/apps-entries.cache"
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(100000))
  if U.write(tmp, "v1:" .. hash .. "\n" .. body) then
    os.rename(tmp, path)
  else
    os.remove(tmp)
  end
end

local function ensure_icon_aliases(entries, hash)
  M._entries_hash = hash
  pcall(function()
    require("signal.icon_aliases").ensure(entries, hash)
  end)
end

local function scan_entries(force)
  if M._entries and not force then return M._entries end
  local dirs = {}
  local by_dir = {}
  for _, dir in ipairs(application_dirs()) do
    if U.exists(dir) then
      dirs[#dirs + 1] = dir
      by_dir[dir] = {}
    end
  end
  local listing_lines = {}
  if #dirs > 0 then
    local quoted = {}
    for _, dir in ipairs(dirs) do quoted[#quoted + 1] = U.shell_quote(dir) end
    local ok, _, listing = U.run("find " .. table.concat(quoted, " ") ..
      " -maxdepth 1 \\( -type f -o -type l \\) -name '*.desktop' -printf '%p\\t%T@\\t%s\\n' 2>/dev/null",
      { log = "/dev/null" })
    if ok then
      for line in (listing or ""):gmatch("[^\n]+") do
        listing_lines[#listing_lines + 1] = line
        local path = line:match("^(.-)\t")
        if path then
          local dir, name = path:match("^(.*)/([^/]+)$")
          if dir and name and by_dir[dir] then
            local names = by_dir[dir]
            names[#names + 1] = name
          end
        end
      end
    end
  end
  table.sort(listing_lines)
  local hash = fnv_hash(table.concat(listing_lines, "\n"))
  local cached = load_entries_cache(hash)
  if cached then
    M._entries = cached
    ensure_icon_aliases(cached, hash)
    return M._entries
  end
  local seen, list, by_id = {}, {}, {}
  for _, dir in ipairs(dirs) do
    local names = by_dir[dir]
    table.sort(names)
    for _, id in ipairs(names) do
      if not seen[id] and id:match("%.desktop$") then
        seen[id] = true
        local e = read_entry(dir .. "/" .. id, id)
        if e then
          list[#list + 1] = e
          by_id[id] = e
        end
      end
    end
  end
  M._entries = { list = list, by_id = by_id }
  save_entries_cache(hash, M._entries)
  ensure_icon_aliases(M._entries, hash)
  return M._entries
end

function M.entries_hash()
  if not M._entries then scan_entries() end
  return M._entries_hash
end

function M.refresh()
  M._entries = nil
  M._entries_hash = nil
  mime_file_cache = {}
  mime_info_cache = {}
  resource_cache = nil
end

function M.visible_entries()
  local out = {}
  for _, e in ipairs(scan_entries().list) do
    if not e.no_display then out[#out + 1] = e end
  end
  return out
end

function M.find(id)
  if not id or id == "" then return nil end
  return scan_entries().by_id[id]
end

local function candidate_sort(list, def)
  local rank = {}
  for i, id in ipairs(def.preferred or {}) do rank[id] = i end
  table.sort(list, function(a, b)
    local ra, rb = rank[a.id], rank[b.id]
    if ra and rb then return ra < rb end
    if ra then return true end
    if rb then return false end
    local na, nb = (a.name or ""):lower(), (b.name or ""):lower()
    if na ~= nb then return na < nb end
    return a.id < b.id
  end)
end

function M.candidates(role_id)
  local def = ROLE_BY_ID[role_id]
  if not def then return {} end
  local out = {}
  for _, e in ipairs(scan_entries().list) do
    if not e.no_display and def.match(e) then out[#out + 1] = e end
  end
  candidate_sort(out, def)
  return out
end

-- ---------------------------------------------------------------------------
-- Configuration and XDG MIME defaults
-- ---------------------------------------------------------------------------

local function read_conf()
  local conf = {}
  local text = U.read(M.CONF) or ""
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local trimmed = line:match("^%s*(.-)%s*$")
    if trimmed ~= "" and not trimmed:match("^#") then
      local k, v = trimmed:match("^([%w_]+)%s*=%s*(.+)$")
      if k then conf[k] = v:match("^%s*(.-)%s*$") end
    end
  end
  return conf
end

local function write_conf_key(key, value)
  local text = U.read(M.CONF) or "# Signal default application preferences\n"
  local lines = {}
  local replaced = false
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    local k = line:match("^([%w_]+)%s*=")
    if k == key then
      lines[#lines + 1] = key .. "=" .. tostring(value)
      replaced = true
    elseif not (line == "" and #lines > 0 and lines[#lines] == "") then
      lines[#lines + 1] = line
    end
  end
  if not replaced then
    if #lines > 0 and lines[#lines] ~= "" then lines[#lines + 1] = "" end
    lines[#lines + 1] = key .. "=" .. tostring(value)
  end
  U.mkdir(M.CONF:match("^(.*)/[^/]+$"))
  return U.write(M.CONF, table.concat(lines, "\n") .. "\n")
end

local function mimeapps_candidates()
  local files = {}
  local function add(path)
    if path and path ~= "" then files[#files + 1] = path end
  end
  local xdg_config = os.getenv("XDG_CONFIG_HOME")
  if not xdg_config or xdg_config == "" then xdg_config = S.HOME .. "/.config" end
  local xdg_data = os.getenv("XDG_DATA_HOME")
  if not xdg_data or xdg_data == "" then xdg_data = S.HOME .. "/.local/share" end
  local config_dirs = os.getenv("XDG_CONFIG_DIRS") or "/etc/xdg"
  local data_dirs = os.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"

  local desktops = {}
  for part in (os.getenv("XDG_CURRENT_DESKTOP") or ""):gmatch("[^:]+") do
    desktops[#desktops + 1] = part
    local lower = part:lower()
    if lower ~= part then desktops[#desktops + 1] = lower end
  end

  for _, d in ipairs(desktops) do add(xdg_config .. "/" .. d .. "-mimeapps.list") end
  add(xdg_config .. "/mimeapps.list")
  for dir in config_dirs:gmatch("[^:]+") do
    for _, d in ipairs(desktops) do add(dir .. "/" .. d .. "-mimeapps.list") end
    add(dir .. "/mimeapps.list")
  end

  local function add_data(base)
    for _, d in ipairs(desktops) do
      add(base .. "/applications/" .. d .. "-mimeapps.list")
    end
    add(base .. "/applications/mimeapps.list")
  end
  add_data(xdg_data)
  for dir in data_dirs:gmatch("[^:]+") do add_data(dir) end
  return files
end

local mime_file_cache = {}
local mime_info_cache = {}
local resource_cache = {}

local function parse_default_file(path, sectioned)
  local cached = mime_file_cache[path]
  if cached ~= nil then return cached end
  local map = {}
  local text = U.read(path)
  if text then
    local in_default = not sectioned
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do
      local trimmed = line:match("^%s*(.-)%s*$")
      if trimmed:match("^%[") then
        in_default = not sectioned
          or trimmed:match("^%[(.-)%]%s*$") == "Default Applications"
      elseif in_default and trimmed ~= "" and not trimmed:match("^#") then
        local k, v = trimmed:match("^([^=]+)=(.*)$")
        if k then map[k:match("^%s*(.-)%s*$")] = v end
      end
    end
  end
  mime_file_cache[path] = map
  return map
end

local function lookup_mimeapps_file(path, mime, sectioned)
  local raw = parse_default_file(path, sectioned ~= false and true or false)[mime]
  if not raw then return nil end
  -- Values may list fallbacks; pick the first installed desktop entry.
  for item in (raw .. ";"):gmatch("([^;]+)") do
    local id = item:match("^%s*(.-)%s*$")
    if id ~= "" and M.find(id) then return id end
  end
  return nil
end

local function data_dirs_list()
  local dirs = {}
  local seen = {}
  for part in (os.getenv("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"):gmatch("[^:]+") do
    if not seen[part] then seen[part] = true; dirs[#dirs + 1] = part end
  end
  local xdg_data = os.getenv("XDG_DATA_HOME")
  if not xdg_data or xdg_data == "" then xdg_data = S.HOME .. "/.local/share" end
  if not seen[xdg_data] then table.insert(dirs, 1, xdg_data) end
  return dirs
end

local function query_mime_default(mime)
  -- Read standard mimeapps.list files directly (skipping generated
  -- mimeinfo.cache / legacy defaults.list, which are association caches rather
  -- than user defaults and can be stale after packages are removed). Spawning
  -- xdg-mime for every role was adding ~200ms to launcher startup.
  if mime_info_cache[mime] ~= nil then return mime_info_cache[mime] or nil end
  for _, path in ipairs(mimeapps_candidates()) do
    local id = lookup_mimeapps_file(path, mime, true)
    if id then mime_info_cache[mime] = id; return id end
  end
  mime_info_cache[mime] = false
  return nil
end

local function fallback_id(role_id, def)
  for _, pref in ipairs(def.preferred or {}) do
    if M.find(pref) then return pref end
  end
  local cands = M.candidates(role_id)
  return cands[1] and cands[1].id or nil
end

local function valid_for_role(def, id)
  local e = id and M.find(id) or nil
  return e ~= nil and def.match ~= nil and def.match(e) == true
end

-- Explicitly configured default for a role (without preferred fallback).
function M.default_id(role_id)
  local def = ROLE_BY_ID[role_id]
  if not def then return nil end
  if def.conf_key then
    return read_conf()[def.conf_key]
  end
  local mime = def.mimes and def.mimes[1]
  return mime and query_mime_default(mime) or nil
end

function M.get(role_id)
  local def = ROLE_BY_ID[role_id]
  if not def then return nil end
  if resource_cache[role_id] ~= nil then
    return resource_cache[role_id] or nil
  end
  local result
  if def.conf_key then
    local id = read_conf()[def.conf_key]
    if valid_for_role(def, id) then result = id else result = fallback_id(role_id, def) end
  else
    local mime = def.mimes and def.mimes[1]
    local id = mime and query_mime_default(mime) or nil
    if valid_for_role(def, id) then result = id else result = fallback_id(role_id, def) end
  end
  resource_cache[role_id] = result or false
  return result
end

function M.set(role_id, id)
  local def = ROLE_BY_ID[role_id]
  if not def then return false, "unknown role: " .. tostring(role_id) end
  if not id or id == "" then return false, "missing application" end
  resource_cache = {}
  if def.conf_key then
    local ok, err = write_conf_key(def.conf_key, id)
    if not ok then return false, err or "could not write " .. M.CONF end
    return true
  end
  local mimes = def.mimes or {}
  if #mimes == 0 then return false, "role has no MIME types" end
  local xdg_mime = U.which("xdg-mime")
  if not xdg_mime then return false, "xdg-mime is not installed" end
  local parts = { U.shell_quote(xdg_mime), "default", U.shell_quote(id) }
  for _, mime in ipairs(mimes) do parts[#parts + 1] = U.shell_quote(mime) end
  local ok, _, out = U.run(table.concat(parts, " "), { log = "/dev/null" })
  if not ok then
    return false, "xdg-mime default failed: " .. U.truncate(out or "", 200)
  end
  mime_file_cache = {}
  mime_info_cache = {}
  return true
end

-- ---------------------------------------------------------------------------
-- Launching desktop entries
-- ---------------------------------------------------------------------------

local function split_exec(str)
  local raw, cur = {}, {}
  local quote = nil
  local i, n = 1, #str
  while i <= n do
    local c = str:sub(i, i)
    if quote then
      if c == quote then
        quote = nil
      elseif c == "\\" and quote == '"' then
        local nx = str:sub(i + 1, i + 1)
        if nx == '"' or nx == "\\" or nx == "$" or nx == "`" then
          cur[#cur + 1] = nx
          i = i + 1
        else
          cur[#cur + 1] = c
        end
      else
        cur[#cur + 1] = c
      end
    else
      if c == "'" or c == '"' then
        quote = c
      elseif c == "\\" then
        local nx = str:sub(i + 1, i + 1)
        if nx ~= "" then
          cur[#cur + 1] = nx
          i = i + 1
        end
      elseif c:match("%s") then
        if #cur > 0 then
          raw[#raw + 1] = table.concat(cur)
          cur = {}
        end
      else
        cur[#cur + 1] = c
      end
    end
    i = i + 1
  end
  if #cur > 0 then raw[#raw + 1] = table.concat(cur) end
  return raw
end

local function expand_exec(e, extra_args)
  extra_args = extra_args or {}
  local out = {}
  for _, token in ipairs(split_exec(e.exec or "")) do
    if token == "%f" or token == "%F" or token == "%u" or token == "%U" then
      for _, arg in ipairs(extra_args) do out[#out + 1] = arg end
    elseif token == "%i" then
      if e.icon and e.icon ~= "" then
        out[#out + 1] = "--icon"
        out[#out + 1] = e.icon
      end
    elseif token == "%c" then
      out[#out + 1] = e.name or ""
    elseif token == "%k" then
      out[#out + 1] = e.path or ""
    elseif token == "%d" or token == "%D" or token == "%n" or token == "%N"
      or token == "%v" or token == "%m" then
      -- Ignore field codes that only matter to desktop launchers.
    else
      local v = token:gsub("%%(%x)", function(code)
        code = code:lower()
        if code == "c" then return e.name or ""
        elseif code == "k" then return e.path or ""
        elseif code == "f" or code == "u" then return extra_args[1] or ""
        else return "" end
      end)
      v = v:gsub("%%%%", "%%")
      if v ~= "" then out[#out + 1] = v end
    end
  end
  return out
end

local function terminal_argv(cmd_argv)
  local term_id = M.get("terminal")
  local e = term_id and M.find(term_id) or nil
  if not e then
    e = M.find("signal-de-alacritty.desktop") or M.find("Alacritty.desktop") or
      M.candidates("terminal")[1]
  end
  local prefix = e and expand_exec(e, {}) or nil
  if not prefix or #prefix == 0 then
    prefix = { U.which("alacritty-sde") or U.which("alacritty") or "alacritty-sde" }
  end
  local base = tostring(prefix[1] or ""):match("([^/]+)$") or tostring(prefix[1] or "")
  local out = {}
  for _, a in ipairs(prefix) do out[#out + 1] = a end
  if base == "gnome-terminal" or base == "kgx" or base == "ptyxis" then
    out[#out + 1] = "--"
  elseif base == "terminator" then
    out[#out + 1] = "-x"
  elseif base == "wezterm" then
    out[#out + 1] = "start"
    out[#out + 1] = "--"
  elseif base == "kitty" then
    -- kitty runs the command directly without a separator.
  else
    out[#out + 1] = "-e"
  end
  for _, a in ipairs(cmd_argv) do out[#out + 1] = a end
  return out
end

local function quote_argv(argv)
  local parts = {}
  for _, a in ipairs(argv) do parts[#parts + 1] = U.shell_quote(a) end
  return table.concat(parts, " ")
end

local function expand_home(path)
  if not path or path == "" then return path end
  if path == "~" then return S.HOME end
  if path:sub(1, 2) == "~/" then return S.HOME .. path:sub(2) end
  return path
end

local function missing_x11_display()
  local display = os.getenv("DISPLAY")
  if display and display ~= "" then return nil end
  -- Niri / xwayland-satellite expose the on-demand X11 socket; launchers
  -- started by older bar processes may not have DISPLAY in their env.
  for n = 0, 49 do
    if U.exists("/tmp/.X11-unix/X" .. n) then return ":" .. n end
  end
  return nil
end

local function launch_detached(argv, cwd)
  local cmd = quote_argv(argv)
  local x11_display = missing_x11_display()
  cwd = expand_home(cwd)
  if cwd and cwd ~= "" then
    -- Desktop Entry Path= is the working directory for the launched app
    -- (e.g. DaVinci Resolve and Discord expect their install cwd).
    if not U.exists(cwd) then cwd = nil end
  end
  if x11_display then
    cmd = "env " .. U.shell_quote("DISPLAY=" .. x11_display) .. " " .. cmd
  end
  if cwd then
    cmd = "sh -c " .. U.shell_quote('cd "$1" && shift && exec "$@"') ..
      " sh " .. U.shell_quote(cwd) .. " " .. cmd
  end
  local prefix = U.which("systemd-run") and
    "setsid systemd-run --user --scope --quiet --collect -- " or "setsid "
  os.execute(prefix .. cmd .. " >/dev/null 2>&1 < /dev/null &")
end

function M.launch_entry(id, args)
  local e = M.find(id)
  if not e then return false, "desktop entry not found: " .. tostring(id) end
  local argv = expand_exec(e, args or {})
  if #argv == 0 then return false, "desktop entry has no Exec: " .. tostring(id) end
  if e.terminal then argv = terminal_argv(argv) end
  launch_detached(argv, e.path_cwd)
  return true
end

function M.launch(role_or_id, args)
  if ROLE_BY_ID[role_or_id] then
    local id = M.get(role_or_id)
    if not id then return false, "no application installed for " .. role_or_id end
    return M.launch_entry(id, args)
  end
  if M.find(role_or_id) then return M.launch_entry(role_or_id, args) end
  return false, "unknown role or desktop entry: " .. tostring(role_or_id)
end

function M.run_in_terminal(cmd_args)
  if not cmd_args or #cmd_args == 0 then return false, "missing terminal command" end
  launch_detached(terminal_argv(cmd_args))
  return true
end

-- Installer helper: discover installed candidates per role. If exactly one app
-- is installed for a role, write it as that role's explicit default. If none is
-- installed, record a recommendation warning (never auto-install packages).
function M.configure_installed(opts, log)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local report = { configured = {}, missing = {}, roles = {} }
  for _, role in ipairs(ROLES) do
    local cands = M.candidates(role.id)
    local names = {}
    for _, e in ipairs(cands) do names[#names + 1] = e.name or e.id end
    local entry = {
      id = role.id,
      label = role.label,
      candidates = {},
      names = names,
    }
    for _, e in ipairs(cands) do entry.candidates[#entry.candidates + 1] = e.id end
    if #cands == 0 then
      local recs = M.RECOMMENDATIONS[role.id] or {}
      local ok_rec, Rec = pcall(require, "signal.recommended_apps")
      if ok_rec and Rec.for_role then
        local curated = Rec.for_role(role.id)
        if #curated > 0 then recs = curated end
      end
      entry.missing = true
      entry.recommendations = recs
      report.missing[#report.missing + 1] = entry
      local pkg_names = {}
      for _, rec in ipairs(recs) do pkg_names[#pkg_names + 1] = rec.pkg end
      log(string.format("%s: no installed application — recommended packages: %s",
        role.label, table.concat(pkg_names, ", ")))
    elseif #cands == 1 then
      local only = cands[1].id
      local only_name = cands[1].name or only
      local explicit = M.default_id(role.id)
      entry.explicit = explicit
      if explicit == only and valid_for_role(role, explicit) then
        entry.configured = only
        log(string.format("%s: only installed option is %s — already set", role.label, only_name))
      elseif dry_run then
        entry.configured = only
        report.configured[#report.configured + 1] = entry
        log(string.format("%s: only installed option is %s — would set as default", role.label, only_name))
      else
        local ok, err = M.set(role.id, only)
        if ok then
          entry.configured = only
          report.configured[#report.configured + 1] = entry
          log(string.format("%s: only installed option is %s — set as default", role.label, only_name))
        else
          entry.error = tostring(err)
          log(string.format("%s: only installed option is %s — could not set default: %s",
            role.label, only_name, tostring(err)))
        end
      end
    else
      local current = M.get(role.id)
      entry.explicit = M.default_id(role.id)
      entry.current = current
      local shown = names
      if #shown > 6 then
        shown = {}
        for i = 1, 6 do shown[i] = names[i] end
        shown[7] = "…"
      end
      log(string.format("%s: %d installed options (%s) — leaving the current choice",
        role.label, #cands, table.concat(shown, ", ")))
    end
    report.roles[#report.roles + 1] = entry
  end
  local path = S.CACHE .. "/install-apps-report.json"
  U.mkdir(S.CACHE)
  local Json = require("signal.json")
  local okw, json = pcall(Json.encode, report)
  if okw and json then U.write(path, json .. "\n") end
  return report
end

return M
