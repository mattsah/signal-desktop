-- XDG startup applications: discover autostart .desktop entries and toggle them.
-- Disabling writes Hidden=true into the user's autostart dir (copying the system
-- entry when the app is only defined there); enabling removes it and drops the
-- override when it becomes redundant. The running systemd user session generates
-- app-*.service units from these files, so toggling takes effect on next login
-- (not immediately).
local S = require("signal")
local U = require("signal.util")

local M = {}

local function user_dir()
  return (os.getenv("XDG_CONFIG_HOME") or (S.HOME .. "/.config")) .. "/autostart"
end

local function system_dirs()
  local out = {}
  for part in (os.getenv("XDG_CONFIG_DIRS") or "/etc/xdg"):gmatch("[^:]+") do
    out[#out + 1] = part .. "/autostart"
  end
  return out
end

-- Sorted *.desktop filenames in a directory (empty when missing).
local function list_desktops(dir)
  if not U.exists(dir) then return {} end
  local ok, _, out = U.run("find " .. U.shell_quote(dir) ..
    " -maxdepth 1 -name '*.desktop' -printf '%f\\n' 2>/dev/null", { log = "/dev/null" })
  if not ok or not out then return {} end
  local names = {}
  for name in out:gmatch("[^\n]+") do names[#names + 1] = name end
  table.sort(names)
  return names
end

-- Parse the first [Desktop Entry] section into a key/value map. Localized keys
-- (Name[xx], Comment[xx], …) are skipped; they don't affect autostart.
local function parse(text)
  local kv = {}
  local in_main = false
  for line in (text or ""):gmatch("[^\r\n]+") do
    if line:match("^%[") then
      in_main = line:match("^%[(.-)%]%s*$") == "Desktop Entry"
    elseif in_main then
      local k, v = line:match("^([%w%-%.]+)%s*=%s*(.-)%s*$")
      if k and kv[k] == nil then kv[k] = v end
    end
  end
  return kv
end

local function is_app(kv)
  return (kv.Type or "Application") == "Application" and (kv.Name or "") ~= ""
end

-- Effective enabled state: Hidden and the GNOME autostart flag are the common
-- toggles; TryExec/OnlyShowIn/NotShowIn are deliberately not evaluated here.
local function enabled_state(kv)
  if kv.Hidden == "true" then return false end
  if kv["X-GNOME-Autostart-enabled"] == "false" then return false end
  return true
end

-- Rewrite a .desktop body so Hidden is set (want=true) or removed (want=false).
local function rewrite_hidden(text, want)
  local lines = {}
  local in_main = false
  local handled = false
  for line in (text:gsub("\n$", "") .. "\n"):gmatch("(.-)\n") do
    if line:match("^%[") then
      in_main = line:match("^%[(.-)%]%s*$") == "Desktop Entry"
    end
    if in_main and line:match("^Hidden%s*=") then
      if want then lines[#lines + 1] = "Hidden=true" end
      handled = true
    else
      lines[#lines + 1] = line
    end
  end
  if want and not handled then
    local out = {}
    local inserted = false
    for _, line in ipairs(lines) do
      out[#out + 1] = line
      if not inserted and line:match("^%[") then
        out[#out + 1] = "Hidden=true"
        inserted = true
      end
    end
    if not inserted then out[#out + 1] = "Hidden=true" end
    lines = out
  end
  return table.concat(lines, "\n") .. "\n"
end

-- System file for an id (text), or nil.
local function system_text(id)
  for _, dir in ipairs(system_dirs()) do
    local text = U.read(dir .. "/" .. id)
    if text then return text end
  end
  return nil
end

-- Two key/value maps are equivalent for autostart purposes.
local function same_kv(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k, v in pairs(b) do if a[k] ~= v then return false end end
  return true
end

-- Whether the parsed body has any keys beyond the header (i.e. is a no-op).
local function no_keys(kv)
  for k in pairs(kv) do
    if k ~= "Type" then return false end
  end
  return true
end

function M.list()
  local by_id = {}
  for _, dir in ipairs(system_dirs()) do
    for _, id in ipairs(list_desktops(dir)) do
      local text = U.read(dir .. "/" .. id)
      local kv = text and parse(text) or nil
      if kv and is_app(kv) then
        by_id[id] = { id = id, name = kv.Name, comment = kv.Comment or "",
          generic = kv.GenericName or "", user = false, kv = kv }
      end
    end
  end
  local udir = user_dir()
  for _, id in ipairs(list_desktops(udir)) do
    local text = U.read(udir .. "/" .. id)
    local kv = text and parse(text) or nil
    if kv and is_app(kv) then
      by_id[id] = { id = id, name = kv.Name, comment = kv.Comment or "",
        generic = kv.GenericName or "", user = true, kv = kv }
    end
  end
  local out = {}
  for id, e in pairs(by_id) do
    out[#out + 1] = {
      id = id,
      name = e.name,
      comment = (e.comment ~= "" and e.comment) or e.generic or "",
      user = e.user,
      enabled = enabled_state(e.kv),
    }
  end
  table.sort(out, function(a, b)
    local na, nb = (a.name or a.id):lower(), (b.name or b.id):lower()
    if na ~= nb then return na < nb end
    return a.id < b.id
  end)
  return out
end

-- Enable or disable an autostart entry by id (the .desktop filename).
function M.set_enabled(id, enabled)
  if not id or id == "" or not id:match("%.desktop$") then
    return false, "invalid autostart id: " .. tostring(id)
  end
  local udir = user_dir()
  local user_path = udir .. "/" .. id
  local user_text = U.read(user_path)
  if enabled then
    if user_text then
      local stripped = rewrite_hidden(user_text, false)
      local sys = system_text(id)
      if (sys and same_kv(parse(stripped), parse(sys)))
          or no_keys(parse(stripped)) then
        os.remove(user_path)
      else
        U.mkdir(udir)
        U.write(user_path, stripped)
      end
    end
    return true
  end
  local source = user_text or system_text(id)
  if not source then return false, "no such autostart entry: " .. id end
  U.mkdir(udir)
  local ok = U.write(user_path, rewrite_hidden(source, true))
  if not ok then return false, "could not write " .. user_path end
  return true
end

return M
