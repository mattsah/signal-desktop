-- Calendar and cloud account backend for Signal Desktop.
-- Standalone (no Python): reads ICS feeds, CalDAV endpoints and local ICS
-- files, expands common recurrences, and keeps a per-account cache plus
-- optional IMAP unread counts.
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")
local OA = require("signal.online_accounts")

local M = {}

M.ACCOUNTS_FILE = S.CONFIG_HOME .. "/signal-de/accounts.json"
M.CACHE_DIR = S.CACHE .. "/calendar"
M.MAIL_CACHE = M.CACHE_DIR .. "/mail.json"
M.EDS_CACHE = M.CACHE_DIR .. "/eds-events.json"
M.LOCAL_ICS = S.HOME .. "/.local/share/evolution/calendar/system/calendar.ics"

local function trim(s) return U.trim(s) end

local function ensure_cache()
  U.mkdir(M.CACHE_DIR)
end

local function read_json(path)
  local text = U.read(path)
  if not text or text == "" then return nil end
  local ok, obj = pcall(JSON.decode, text)
  if ok and type(obj) == "table" then return obj end
  return nil
end

local function write_json_private(path, obj)
  U.mkdir(path:match("^(.*)/[^/]+$"))
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(100000, 999999))
  local ok = U.write(tmp, JSON.encode(obj) .. "\n")
  if not ok then return false end
  os.execute("chmod 600 " .. U.shell_quote(tmp))
  local renamed = os.rename(tmp, path)
  if not renamed then
    os.remove(tmp)
    return false
  end
  return true
end

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------

function M.load_accounts()
  local obj = read_json(M.ACCOUNTS_FILE)
  local list = obj and obj.accounts or {}
  local out = {}
  if type(list) == "table" then
    for _, a in ipairs(list) do
      if type(a) == "table" then
        local id = tostring(a.id or "")
        if id == "" then
          id = tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
        end
        out[#out + 1] = {
          id = id,
          name = trim(a.name or ""),
          email = trim(a.email or ""),
          calendar_type = a.calendar_type == "caldav" and "caldav"
            or (a.calendar_type == "local" and "local" or "ics"),
          calendar_url = trim(a.calendar_url or ""),
          username = trim(a.username or ""),
          password = tostring(a.password or ""),
          imap_host = trim(a.imap_host or ""),
          imap_port = tonumber(a.imap_port) or 993,
          imap_username = trim(a.imap_username or ""),
          imap_password = tostring(a.imap_password or ""),
          imap_tls = a.imap_tls ~= false,
        }
      end
    end
  end
  return out
end

function M.save_accounts(accounts)
  local list = {}
  for _, a in ipairs(accounts or {}) do
    local id = tostring(a.id or "")
    if id == "" then
      id = tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
    end
    list[#list + 1] = {
      id = id,
      name = trim(a.name or ""),
      email = trim(a.email or ""),
      calendar_type = a.calendar_type == "caldav" and "caldav"
        or (a.calendar_type == "local" and "local" or "ics"),
      calendar_url = trim(a.calendar_url or ""),
      username = trim(a.username or ""),
      password = tostring(a.password or ""),
      imap_host = trim(a.imap_host or ""),
      imap_port = tonumber(a.imap_port) or 993,
      imap_username = trim(a.imap_username or ""),
      imap_password = tostring(a.imap_password or ""),
      imap_tls = a.imap_tls ~= false,
    }
  end
  return write_json_private(M.ACCOUNTS_FILE, { accounts = list })
end

function M.calendar_accounts()
  local out = {}
  for _, a in ipairs(M.load_accounts()) do
    if a.calendar_url ~= "" then out[#out + 1] = a end
  end
  return out
end

function M.has_calendars()
  if #M.calendar_accounts() > 0 then return true end
  local ok, accounts = pcall(OA.accounts)
  if ok and type(accounts) == "table" then
    for _, account in ipairs(accounts) do
      if account.calendar then return true end
    end
  end
  return false
end

function M.events_placeholder(syncing, has_calendars)
  if syncing then return "Syncing calendars…" end
  if not has_calendars then
    return "No calendars connected — add an account to see events"
  end
  return "No upcoming events"
end

function M.mail_status_text(account, syncing)
  if account and tonumber(account.unread) ~= nil then
    return tostring(account.unread) .. " unread"
  end
  if syncing then return "Syncing…" end
  if account and account.error and account.error ~= "" then return account.error end
  return "Unavailable"
end

function M.mail_accounts()
  local out = {}
  for _, a in ipairs(M.load_accounts()) do
    if a.imap_host ~= "" then out[#out + 1] = a end
  end
  return out
end

local function account_cache_file(account, suffix)
  ensure_cache()
  local safe = tostring(account.id or "account"):gsub("[^%w_.-]", "_")
  return M.CACHE_DIR .. "/" .. safe .. "." .. (suffix or "ics")
end

local function mtime(path)
  local ok, _, out = U.run("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null",
    { log = "/dev/null" })
  if not ok then return nil end
  return tonumber((out or ""):match("%d+"))
end

local function write_netrc(account)
  local user = account.username or ""
  local pass = account.password or ""
  if user == "" and pass == "" then return nil end
  local url = account.calendar_url or ""
  local host = url:match("^%a+://([^/:]+)") or url:match("^([^/:]+)") or ""
  ensure_cache()
  local path = M.CACHE_DIR .. "/netrc." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
  local safe_user = user:gsub("[\r\n]", "")
  local safe_pass = pass:gsub("[\r\n]", "")
  local text = string.format("machine %s login %s password %s\n", host, safe_user, safe_pass)
  local f = io.open(path, "w")
  if not f then return nil end
  f:write(text)
  f:close()
  os.execute("chmod 600 " .. U.shell_quote(path))
  return path
end

-- ---------------------------------------------------------------------------
-- ICS parsing
-- ---------------------------------------------------------------------------

local function unescape_text(s)
  s = tostring(s or "")
  s = s:gsub("\\n", "\n"):gsub("\\N", "\n")
  s = s:gsub("\\,", ","):gsub("\\;", ";")
  s = s:gsub("\\\\", "\\")
  return s
end

local function local_offset_seconds()
  local now = os.time()
  local local_epoch = os.time(os.date("*t", now))
  local utc_as_local = os.time(os.date("!*t", now))
  return local_epoch - utc_as_local
end

local function epoch_local(y, mo, d, h, mi, s)
  local ok, t = pcall(os.time, {
    year = y, month = mo, day = d, hour = h or 0, min = mi or 0, sec = s or 0,
  })
  return ok and t or nil
end

local function epoch_utc(y, mo, d, h, mi, s)
  local t = epoch_local(y, mo, d, h, mi, s)
  if not t then return nil end
  return t + local_offset_seconds()
end

local function parse_dt(value, params)
  value = trim(value)
  params = params or ""
  local y, mo, d, hh, mm, ss
  if value:match("^%d%d%d%d%d%d%d%d$") then
    y, mo, d = value:match("^(%d%d%d%d)(%d%d)(%d%d)$")
    local t = epoch_local(tonumber(y), tonumber(mo), tonumber(d), 0, 0, 0)
    return t, true
  end
  y, mo, d, hh, mm, ss = value:match("^(%d%d%d%d)(%d%d)(%d%d)T(%d%d)(%d%d)(%d%d?)$")
  if not y then return nil, false end
  local t
  if value:match("Z$") or params:match("VALUE=DATE%-TIME") and value:match("Z$") then
    t = epoch_utc(tonumber(y), tonumber(mo), tonumber(d), tonumber(hh), tonumber(mm), tonumber(ss))
  else
    t = epoch_local(tonumber(y), tonumber(mo), tonumber(d), tonumber(hh), tonumber(mm), tonumber(ss))
  end
  if not t and value:match("Z$") then
    -- Retry with the Z stripped if the first pattern did not consume it.
    y, mo, d, hh, mm, ss = value:match("^(%d%d%d%d)(%d%d)(%d%d)T(%d%d)(%d%d)(%d%d?)Z$")
    if y then
      t = epoch_utc(tonumber(y), tonumber(mo), tonumber(d), tonumber(hh), tonumber(mm), tonumber(ss))
    end
  end
  return t, false
end

local function parse_dt_safe(value, params)
  value = trim(value)
  local v = value:match("Z$") and value or value
  local y, mo, d, hh, mm, ss
  if v:match("^%d%d%d%d%d%d%d%d$") then
    y, mo, d = v:match("^(%d%d%d%d)(%d%d)(%d%d)$")
    return epoch_local(tonumber(y), tonumber(mo), tonumber(d), 0, 0, 0), true
  end
  y, mo, d, hh, mm, ss = v:match("^(%d%d%d%d)(%d%d)(%d%d)T(%d%d)(%d%d)(%d%d?)Z?$")
  if not y then return nil, false end
  local function f(k) return tonumber(k) or 0 end
  local t
  if v:match("Z$") then
    t = epoch_utc(f(y), f(mo), f(d), f(hh), f(mm), f(ss))
  else
    t = epoch_local(f(y), f(mo), f(d), f(hh), f(mm), f(ss))
  end
  return t, false
end

local function parse_duration(value)
  value = trim(value)
  if value == "" then return nil end
  local sign = 1
  if value:sub(1, 1) == "-" then sign = -1; value = value:sub(2)
  elseif value:sub(1, 1) == "+" then value = value:sub(2) end
  local weeks = tonumber(value:match("(%d+)W")) or 0
  local days = tonumber(value:match("(%d+)D")) or 0
  local time_part = value:match("T(.*)$") or ""
  local hours = tonumber(time_part:match("(%d+)H")) or 0
  local mins = tonumber(time_part:match("(%d+)M")) or 0
  local secs = tonumber(time_part:match("(%d+)S")) or 0
  local total = weeks * 7 * 86400 + days * 86400 + hours * 3600 + mins * 60 + secs
  return total * sign
end

local function parse_property(line)
  local left, value = line:match("^([^:]+):(.*)$")
  if not left then return nil end
  local name, params = left:match("^([^;]+)(.*)$")
  if not name then return nil end
  return name:upper(), params or "", value
end

local function parse_rrule(value)
  local r = { byday = {} }
  for part in (value or ""):gmatch("[^;]+") do
    local k, v = part:match("^([^=]+)=(.*)$")
    if k then
      k = k:upper()
      if k == "FREQ" then r.freq = v:upper()
      elseif k == "INTERVAL" then r.interval = math.max(1, tonumber(v) or 1)
      elseif k == "COUNT" then r.count = tonumber(v)
      elseif k == "UNTIL" then
        local t = parse_dt_safe(v, "")
        r.until_epoch = t
      elseif k == "BYDAY" then
        for day in v:gmatch("[^,]+") do
          local code = day:match("([A-Z]+)$")
          if code then r.byday[#r.byday + 1] = code end
        end
      end
    end
  end
  return r
end

local NUMBER_TO_DAY = { [0] = "SU", [1] = "MO", [2] = "TU", [3] = "WE", [4] = "TH", [5] = "FR", [6] = "SA" }

local function add_occurrence(events, ev, start_epoch, end_epoch)
  local copy = {}
  for k, v in pairs(ev) do copy[k] = v end
  copy.start = start_epoch
  copy["end"] = end_epoch
  events[#events + 1] = copy
end

local function expand_recurrence(ev, window_start, window_end, out)
  local r = ev.rrule
  if not r or not r.freq then
    if ev["end"] >= window_start and ev.start <= window_end then out[#out + 1] = ev end
    return
  end
  local base = ev.start
  local dur = math.max(0, ev["end"] - ev.start)
  if dur == 0 then dur = ev.all_day and 86400 or 3600 end
  local interval = r.interval or 1

  local base_t = os.date("*t", base)
  local base_day = epoch_local(base_t.year, base_t.month, base_t.day, 0, 0, 0)
  -- Compute how many days between base and window start to avoid iterating
  -- decades of history.
  local start_t = os.date("*t", window_start)
  local start_day = epoch_local(start_t.year, start_t.month, start_t.day, 0, 0, 0)
  local first_offset = math.floor((start_day - base_day) / 86400)
  if first_offset < 0 then first_offset = 0 end
  -- Back up one week for BYDAY lookups, but never count occurrences that
  -- precede the series start (DTSTART) against COUNT or emit them.
  first_offset = math.max(0, first_offset - 7)

  local max_steps = 8000
  local count = 0
  for day_i = first_offset, first_offset + 3660 do
    if day_i > max_steps then break end
    local occ_day = base_day + day_i * 86400
    local occ_start = base + day_i * 86400
    if occ_start > window_end then break end
    local occ_t = os.date("*t", occ_day)
    local matches = false
    if r.freq == "DAILY" then
      matches = (day_i % interval) == 0
    elseif r.freq == "WEEKLY" then
      local week_i = math.floor(day_i / 7)
      if week_i % interval == 0 then
        if #r.byday == 0 then
          matches = ((day_i % 7) == 0)
        else
          local code = NUMBER_TO_DAY[occ_t.wday % 7]
          for _, d in ipairs(r.byday) do
            if d == code then matches = true; break end
          end
          -- Only count the base week for BYDAY matching; weekday comparisons
          -- alone are sufficient across weeks.
        end
      end
    elseif r.freq == "MONTHLY" then
      local months = (occ_t.year - base_t.year) * 12 + (occ_t.month - base_t.month)
      matches = months >= 0 and months % interval == 0 and occ_t.day == base_t.day
    elseif r.freq == "YEARLY" then
      local years = occ_t.year - base_t.year
      matches = years >= 0 and years % interval == 0
        and occ_t.month == base_t.month and occ_t.day == base_t.day
    end
    if matches and day_i >= 0 then
      count = count + 1
      if r.count and count > r.count then break end
      if r.until_epoch and occ_start > r.until_epoch then break end
      if occ_start >= window_start and occ_start <= window_end then
        add_occurrence(out, ev, occ_start, occ_start + dur)
      end
    end
  end
end

function M.parse_ics(text, account, window_start, window_end)
  if not text or text == "" then return {} end
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("\n[ \t]", "")
  window_start = window_start or (os.time() - 86400)
  window_end = window_end or (os.time() + 31 * 86400)
  local blocks = {}
  local cur, in_alarm = nil, false
  for line in (text .. "\n"):gmatch("(.-)\n") do
    if line == "BEGIN:VEVENT" then
      cur = {}
    elseif line == "END:VEVENT" then
      if cur then blocks[#blocks + 1] = cur end
      cur = nil
      in_alarm = false
    elseif cur then
      if line == "BEGIN:VALARM" then
        in_alarm = true
      elseif line == "END:VALARM" then
        in_alarm = false
      elseif not in_alarm then
        local name, params, value = parse_property(line)
        if name == "DTSTART" then
          local t, all_day = parse_dt_safe(value, params)
          cur.start = t
          cur.all_day = all_day
        elseif name == "DTEND" then
          cur["end"] = parse_dt_safe(value, params)
        elseif name == "DURATION" then
          cur.duration = parse_duration(value)
        elseif name == "SUMMARY" then
          cur.summary = unescape_text(value)
        elseif name == "LOCATION" then
          cur.location = unescape_text(value)
        elseif name == "DESCRIPTION" then
          cur.description = unescape_text(value)
        elseif name == "UID" then
          cur.uid = trim(value)
        elseif name == "RRULE" then
          cur.rrule = parse_rrule(value)
        elseif name == "RECURRENCE-ID" then
          cur.recurrence_id = trim(value)
        elseif name == "STATUS" then
          cur.status = trim(value):upper()
        elseif name == "TRANSP" then
          cur.transp = trim(value):upper()
        end
      end
    end
  end

  local parsed = {}
  for _, raw in ipairs(blocks) do
    if raw.start and raw.summary and raw.status ~= "CANCELLED" then
      local st = raw.start
      local en = raw["end"] or raw.start
      if type(en) == "table" then en = raw.start end
      if raw.duration then en = st + raw.duration end
      if not en or en <= st then
        en = st + (raw.all_day and 86400 or 3600)
      end
      parsed[#parsed + 1] = {
        start = st,
        ["end"] = en,
        all_day = raw.all_day == true,
        summary = raw.summary,
        location = raw.location or "",
        description = raw.description or "",
        uid = raw.uid or "",
        rrule = raw.rrule,
        status = raw.status or "",
        account_id = account and account.id or "local",
        account_name = account and account.name or "Local",
        account_email = account and account.email or "",
      }
    end
  end

  local out = {}
  for _, ev in ipairs(parsed) do
    expand_recurrence(ev, window_start, window_end, out)
  end
  table.sort(out, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    return a.summary < b.summary
  end)
  return out
end

-- ---------------------------------------------------------------------------
-- Calendar fetching (ICS / CalDAV / local / EDS local file)
-- ---------------------------------------------------------------------------

local function shell_curl_base(account)
  return "curl -fsSL --max-time 20"
end

local function curl_auth_files(account, extra_args)
  local netrc = write_netrc(account)
  if netrc then
    return " --netrc-file " .. U.shell_quote(netrc), netrc
  end
  return "", nil
end

local function xml_escape(s)
  return tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    :gsub('"', "&quot;")..""
end

local function xml_unescape(s)
  s = tostring(s or "")
  s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
    :gsub("&apos;", "'"):gsub("&amp;", "&")
  s = s:gsub("&#x(%x+);", function(h)
    local cp = tonumber(h, 16)
    return cp and utf8.char(cp) or ""
  end)
  s = s:gsub("&#(%d+);", function(d)
    local cp = tonumber(d)
    return cp and utf8.char(cp) or ""
  end)
  return s
end

local function utc_iso(epoch)
  return os.date("!%Y%m%dT%H%M%SZ", epoch)
end

local function fetch_caldav(account, force)
  local now = os.time()
  local cache = account_cache_file(account, "ics")
  local mt = mtime(cache)
  if not force and mt and (now - mt) < 300 then
    return U.read(cache) or ""
  end
  local auth, netrc = curl_auth_files(account)
  ensure_cache()
  local xml_path = M.CACHE_DIR .. "/caldav-query-" .. tostring(os.time()) .. "-" ..
    tostring(math.random(100000, 999999)) .. ".xml"
  local body = string.format([[
<?xml version="1.0" encoding="utf-8"?>
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><c:calendar-data/></d:prop>
  <c:filter>
    <c:comp-filter name="VCALENDAR">
      <c:comp-filter name="VEVENT">
        <c:time-range start="%s" end="%s"/>
      </c:comp-filter>
    </c:comp-filter>
  </c:filter>
</c:calendar-query>
]], utc_iso(now - 86400), utc_iso(now + 60 * 86400))
  assert(U.write(xml_path, body))
  local cmd = shell_curl_base(account) .. auth ..
    " -X REPORT -H " .. U.shell_quote("Depth: 1") ..
    " -H " .. U.shell_quote("Content-Type: application/xml; charset=utf-8") ..
    " --data-binary @" .. U.shell_quote(xml_path) ..
    " " .. U.shell_quote(account.calendar_url) .. " 2>/dev/null"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  os.remove(xml_path)
  if netrc then os.remove(netrc) end
  if not ok or not out or out == "" then return U.read(cache) or "" end
  local parts = {}
  for data in out:gmatch("<[^>]*[Cc]alendar%-data[^>]*>(.-)</[^>]*[Cc]alendar%-data>") do
    parts[#parts + 1] = xml_unescape(data)
  end
  if #parts == 0 then return U.read(cache) or "" end
  local text = table.concat(parts, "\n")
  U.write(cache, text)
  return text
end

local function fetch_ics(account, force)
  local now = os.time()
  local cache = account_cache_file(account, "ics")
  local mt = mtime(cache)
  if not force and mt and (now - mt) < 300 then
    return U.read(cache) or ""
  end
  local auth, netrc = curl_auth_files(account)
  local cmd = shell_curl_base(account) .. auth .. " " ..
    U.shell_quote(account.calendar_url) .. " 2>/dev/null"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if netrc then os.remove(netrc) end
  if ok and out and out ~= "" then
    ensure_cache()
    U.write(cache, out)
    return out
  end
  return U.read(cache) or ""
end

function M.fetch_calendar(account, force)
  if not account or not account.calendar_url or account.calendar_url == "" then
    return ""
  end
  if account.calendar_type == "local" then
    local path = account.calendar_url:gsub("^file://", "")
    return U.read(path) or ""
  end
  if account.calendar_type == "caldav" then
    return fetch_caldav(account, force)
  end
  return fetch_ics(account, force)
end

-- ---------------------------------------------------------------------------
-- Mail unread counts (IMAP via curl, optional)
-- ---------------------------------------------------------------------------

local function read_mail_cache()
  return read_json(M.MAIL_CACHE) or { accounts = {} }
end

local function parse_search_count(out)
  if not out then return nil end
  local count = 0
  local found = false
  for line in (out .. "\n"):gmatch("(.-)\n") do
    if line:find("SEARCH", 1, true) then
      for _ in line:gmatch("%d+") do count = count + 1; found = true end
    end
  end
  if not found then return nil end
  return count
end

local function fetch_mail_unread(account, force)
  if not account or account.imap_host == "" then return nil end
  local cache = read_mail_cache()
  local key = account.id
  local entry = cache.accounts[key]
  local now = os.time()
  if not force and entry and (now - (tonumber(entry.updated) or 0)) < 300 then
    return tonumber(entry.unread)
  end
  local user = account.imap_username ~= "" and account.imap_username or account.username
  local pass = account.imap_password ~= "" and account.imap_password or account.password
  local netrc = nil
  if user ~= "" or pass ~= "" then
    ensure_cache()
    netrc = M.CACHE_DIR .. "/imap-netrc." .. tostring(os.time()) .. "-" ..
      tostring(math.random(100000, 999999))
    local f = io.open(netrc, "w")
    if f then
      f:write("machine " .. account.imap_host .. " login " .. user ..
        " password " .. pass:gsub("[\r\n]", "") .. "\n")
      f:close()
      os.execute("chmod 600 " .. U.shell_quote(netrc))
    else
      netrc = nil
    end
  end
  local scheme = account.imap_tls and "imaps" or "imap"
  local port = tonumber(account.imap_port) or 993
  local url = string.format("%s://%s:%d/INBOX", scheme, account.imap_host, port)
  local cmd = "curl -fsS --max-time 12"
  if netrc then cmd = cmd .. " --netrc-file " .. U.shell_quote(netrc) end
  cmd = cmd .. " " .. U.shell_quote(url) ..
    " --request " .. U.shell_quote("SEARCH UNSEEN") .. " 2>/dev/null"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if netrc then os.remove(netrc) end
  if ok and out and out ~= "" then
    local count = parse_search_count(out)
    if count then
      cache.accounts[key] = { unread = count, updated = now, email = account.email }
      write_json_private(M.MAIL_CACHE, cache)
      return count
    end
  end
  if entry then return tonumber(entry.unread) end
  return nil
end

function M.mail_summary(opts)
  opts = opts or {}
  local out = {}
  local cache = read_mail_cache()
  for _, account in ipairs(M.mail_accounts()) do
    local unread
    if opts.cache_only then
      local entry = cache.accounts[account.id]
      unread = entry and tonumber(entry.unread) or nil
    else
      unread = fetch_mail_unread(account, opts.force == true)
    end
    out[#out + 1] = {
      id = account.id,
      name = account.name,
      email = account.email,
      host = account.imap_host,
      unread = unread,
      error = unread == nil and "Unavailable" or "",
    }
  end
  local ok_goa, goa = pcall(OA.mail_summary, opts)
  if ok_goa and type(goa) == "table" then
    for _, item in ipairs(goa) do out[#out + 1] = item end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- Sync and upcoming event collection
-- ---------------------------------------------------------------------------

-- Cached calendar/mail data for the dropdown's first frame. The CLI computes
-- this before loading the GTK GUI so the menu paints populated immediately.
function M.dropdown_snapshot(opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local list = M.upcoming({ cache_only = true, days = 14, now = now })
  local events = {}
  for _, ev in ipairs(list) do
    if (ev["end"] or ev.start) >= now - 3600 then
      events[#events + 1] = ev
    end
  end
  return {
    now = now,
    events = events,
    mail = M.mail_summary({ cache_only = true }),
    has_calendars = M.has_calendars(),
  }
end

function M.sync_running()
  local p = io.popen("pgrep -f '[s]ignal-de-calendar --sync' 2>/dev/null")
  local running = p and p:read("*l")
  if p then p:close() end
  return running ~= nil and running ~= ""
end

-- Spawn a background sync when accounts exist and the cached sync is stale.
-- Called after the calendar dropdown has painted so account D-Bus/stat probes
-- never delay opening the menu.
function M.spawn_sync_if_needed()
  local has_goa = false
  local ok_acc, goa = pcall(OA.accounts)
  if ok_acc and type(goa) == "table" and #goa > 0 then has_goa = true end
  if #M.load_accounts() == 0 and not has_goa then return false end
  local sync_file = M.CACHE_DIR .. "/sync.json"
  local mt = mtime(sync_file) or 0
  local accounts_mt = mtime(M.ACCOUNTS_FILE) or 0
  local goa_mt = mtime(S.CONFIG_HOME .. "/goa-1.0/accounts.conf") or 0
  if os.time() - mt < 60 and mt >= accounts_mt and mt >= goa_mt then
    return M.sync_running()
  end
  if M.sync_running() then return true end
  U.spawn_detached(U.shell_quote(S.ROOT .. "/bin/signal-de-calendar") .. " --sync")
  return true
end

function M.sync(opts)
  opts = opts or {}
  ensure_cache()
  local accounts = M.load_accounts()
  local now = os.time()
  local result = { ok = true, calendars = {}, mail = {}, updated = now }
  for _, account in ipairs(accounts) do
    if account.calendar_url ~= "" then
      local text = M.fetch_calendar(account, true)
      result.calendars[#result.calendars + 1] = {
        id = account.id,
        name = account.name,
        ok = text ~= nil and text ~= "",
      }
    end
    if not opts.calendars_only and account.imap_host ~= "" then
      local unread = fetch_mail_unread(account, true)
      result.mail[#result.mail + 1] = { id = account.id, unread = unread }
    end
  end
  -- Refresh GNOME Online Accounts calendars through Evolution Data Server.
  local eds_start = now - 7 * 86400
  local eds_end = now + 60 * 86400
  local ok_eds, eds = pcall(OA.calendar_texts, eds_start, eds_end, { refresh = true })
  if not ok_eds or type(eds) ~= "table" then
    eds = { sources = {}, texts = {}, errors = { tostring(eds) } }
  end
  local eds_events = {}
  for _, item in ipairs(eds.texts or {}) do
    local list = M.parse_ics(item.ics, item.account, eds_start, eds_end)
    for _, ev in ipairs(list) do eds_events[#eds_events + 1] = ev end
  end
  table.sort(eds_events, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    return a.summary < b.summary
  end)
  write_json_private(M.EDS_CACHE, { updated = now, events = eds_events })
  result.online = {
    sources = eds.sources or {},
    errors = eds.errors or {},
    events = #eds_events,
  }
  -- Refresh GOA mail unread counts into the GOA mail cache.
  if not opts.calendars_only then
    local ok_gm, gm = pcall(OA.mail_summary, { force = true })
    if ok_gm and type(gm) == "table" then
      result.mail_goa = gm
    end
  end
  write_json_private(M.CACHE_DIR .. "/sync.json", result)
  return result
end

function M.upcoming(opts)
  opts = opts or {}
  local now = opts.now or os.time()
  local days = opts.days or 14
  local window_start = now - 86400
  local window_end = now + days * 86400
  local events = {}
  local caps = OA.capabilities()
  local eds_cache_path = U.exists(M.EDS_CACHE)
  -- Without EDS GI access or an EDS cache, fall back to the local store file.
  if not caps.eds and not eds_cache_path and U.exists(M.LOCAL_ICS) then
    local text = U.read(M.LOCAL_ICS)
    if text and text:find("BEGIN:VEVENT", 1, true) then
      local local_events = M.parse_ics(text, {
        id = "local", name = "Local Calendar", email = "",
      }, window_start, window_end)
      for _, ev in ipairs(local_events) do events[#events + 1] = ev end
    end
  end
  -- Cached EDS/GOA calendars (system local calendar + online providers).
  if caps.eds or opts.cache_only or eds_cache_path then
    local eds_cache = read_json(M.EDS_CACHE)
    if eds_cache and type(eds_cache.events) == "table" then
      for _, ev in ipairs(eds_cache.events) do
        if type(ev) == "table" and ev.start and ev["end"] then
          local e_start = tonumber(ev.start)
          local e_end = tonumber(ev["end"])
          if e_start and e_end and e_end >= window_start and e_start <= window_end then
            events[#events + 1] = ev
          end
        end
      end
    end
  end
  for _, account in ipairs(M.calendar_accounts()) do
    local text
    if opts.cache_only then
      if account.calendar_type == "local" then
        text = M.fetch_calendar(account, false)
      else
        text = U.read(account_cache_file(account, "ics"))
      end
    else
      text = M.fetch_calendar(account, opts.force == true)
    end
    if text and text ~= "" then
      local list = M.parse_ics(text, account, window_start, window_end)
      for _, ev in ipairs(list) do events[#events + 1] = ev end
    end
  end
  table.sort(events, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    return a.summary < b.summary
  end)
  return events
end

return M
