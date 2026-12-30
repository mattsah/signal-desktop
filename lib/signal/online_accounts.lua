-- GNOME Online Accounts + Evolution Data Server bridge for Signal Desktop.
-- Uses the standalone GOA daemon/UI and EDS backends without GNOME Shell or
-- Evolution: GOA handles provider sign-in/OAuth tokens (system keyring), ECal
-- exposes synced calendars, and GOA Mail/IMAP provides unread counts.
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")

local M = {}

M.MAIL_CACHE = S.CACHE .. "/calendar/goa-mail.json"

local loaded = false
local lgi, Goa, EDataServer, ECal, ICal

local function ensure_loaded()
  if loaded then return lgi ~= nil end
  loaded = true
  local ok, mod = pcall(require, "lgi")
  if not ok or not mod then return false end
  lgi = mod
  local ok_g, g = pcall(lgi.require, "Goa", "1.0")
  if ok_g then Goa = g end
  local ok_s, s = pcall(lgi.require, "EDataServer", "1.2")
  if ok_s then EDataServer = s end
  local ok_c, c = pcall(lgi.require, "ECal", "2.0")
  if ok_c then ECal = c end
  local ok_i, i = pcall(lgi.require, "ICalGLib", "3.0")
  if ok_i then ICal = i end
  return true
end

function M.capabilities()
  ensure_loaded()
  return {
    goa = Goa ~= nil,
    eds = EDataServer ~= nil and ECal ~= nil,
    ecal = ECal ~= nil,
    ical = ICal ~= nil,
  }
end

function M.available()
  local c = M.capabilities()
  return c.goa or c.eds
end

local function trim(s) return U.trim(s) end

local function ensure_cache()
  U.mkdir(S.CACHE .. "/calendar")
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
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000, 999999))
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

local function read_mail_cache()
  return read_json(M.MAIL_CACHE) or { accounts = {} }
end

-- Read a GObject property from a GOA proxy safely (direct lgi property access,
-- then cached GVariant fallback via the D-Bus interface name).
local function proxy_prop(proxy, snake, pascal)
  if not proxy then return nil end
  local ok, val = pcall(function() return proxy[snake] end)
  if ok and val ~= nil then return val end
  local ok2, v = pcall(function() return proxy:get_cached_property(pascal) end)
  if ok2 and v ~= nil then
    local ok3, unpacked = pcall(function() return v.value end)
    if ok3 then return unpacked end
  end
  return nil
end

local function goa_client()
  ensure_loaded()
  if not Goa then return nil end
  local ok, client = pcall(Goa.Client.new_sync, nil)
  if ok and client then return client end
  return nil
end

local function account_id(obj, account, mail)
  local id = proxy_prop(account, "id", "Id")
  if id and id ~= "" then return tostring(id) end
  local email = proxy_prop(mail, "email_address", "EmailAddress")
  if email and email ~= "" then return tostring(email) end
  local identity = proxy_prop(account, "identity", "Identity")
  return tostring(identity or "account")
end

-- ---------------------------------------------------------------------------
-- GOA account listing (read-only; changes are managed by GOA's own UI)
-- ---------------------------------------------------------------------------

function M.accounts()
  local out = {}
  local client = goa_client()
  if not client then return out end
  local ok, objects = pcall(function() return client:get_accounts() end)
  if not ok or type(objects) ~= "table" then return out end
  for _, obj in ipairs(objects) do
    local ok_a, account = pcall(function() return obj:get_account() end)
    if ok_a and account then
      local cal = nil
      local mail = nil
      pcall(function() cal = obj:get_calendar() end)
      pcall(function() mail = obj:get_mail() end)
      local provider_name = proxy_prop(account, "provider_name", "ProviderName") or "Account"
      local provider_type = proxy_prop(account, "provider_type", "ProviderType") or ""
      local identity = proxy_prop(account, "identity", "Identity") or ""
      local presentation = proxy_prop(account, "presentation_identity", "PresentationIdentity")
        or proxy_prop(mail, "email_address", "EmailAddress") or identity
      local cal_disabled = proxy_prop(account, "calendar_disabled", "CalendarDisabled") == true
      local mail_disabled = proxy_prop(account, "mail_disabled", "MailDisabled") == true
      local has_calendar = cal ~= nil and not cal_disabled
      local has_mail = mail ~= nil and not mail_disabled
      local email = proxy_prop(mail, "email_address", "EmailAddress")
        or (tostring(presentation):find("@", 1, true) and tostring(presentation) or "")
      out[#out + 1] = {
        id = account_id(obj, account, mail),
        provider_name = tostring(provider_name),
        provider_type = tostring(provider_type),
        identity = tostring(identity),
        presentation_identity = tostring(presentation),
        email = tostring(email or ""),
        calendar = has_calendar,
        mail = has_mail,
        imap_host = trim(tostring(proxy_prop(mail, "imap_host", "ImapHost") or "")),
        imap_port = tonumber(proxy_prop(mail, "imap_port", "ImapPort")) or 0,
        imap_user = trim(tostring(proxy_prop(mail, "imap_user_name", "ImapUserName")
          or proxy_prop(mail, "email_address", "EmailAddress") or "")),
        imap_ssl = proxy_prop(mail, "imap_use_ssl", "ImapUseSsl") ~= false,
        smtp_host = trim(tostring(proxy_prop(mail, "smtp_host", "SmtpHost") or "")),
        smtp_port = tonumber(proxy_prop(mail, "smtp_port", "SmtpPort")) or 0,
        smtp_ssl = proxy_prop(mail, "smtp_use_ssl", "SmtpUseSsl") ~= false,
      }
    end
  end
  table.sort(out, function(a, b)
    if a.provider_name ~= b.provider_name then
      return a.provider_name:lower() < b.provider_name:lower()
    end
    return a.presentation_identity < b.presentation_identity
  end)
  return out
end

function M.account_signature()
  local parts = {}
  for _, a in ipairs(M.accounts()) do
    parts[#parts + 1] = a.id .. ":" .. a.provider_type .. ":" ..
      tostring(a.calendar) .. ":" .. tostring(a.mail)
  end
  return table.concat(parts, "|")
end

function M.ui_binary()
  return U.which("gnome-online-accounts-gtk")
end

-- ---------------------------------------------------------------------------
-- EDS calendar sources + event data
-- ---------------------------------------------------------------------------

local function resolve_parent_name(reg, src)
  local ok, parent_uid = pcall(function() return src:get_parent() end)
  if not ok or not parent_uid or parent_uid == "" then return "" end
  local ok2, parent = pcall(function() return reg:ref_source(parent_uid) end)
  if not ok2 or not parent then return "" end
  local ok3, name = pcall(function() return parent:get_display_name() end)
  if not ok3 or not name then return "" end
  -- Only surface a parent account identity when it looks like an account
  -- (email or real name), not generic built-in stubs such as "On This Computer".
  if tostring(name):find("@", 1, true) then return tostring(name) end
  return ""
end

local function calendar_sources(reg)
  local list = {}
  local ok, sources = pcall(function() return reg:list_sources() end)
  if not ok or type(sources) ~= "table" then return list end
  for _, src in ipairs(sources) do
    local enabled = true
    pcall(function() enabled = src.enabled end)
    if enabled ~= false then
      local ok_cal, cal = pcall(function() return src:get_extension("Calendar") end)
      if ok_cal and cal then
        local backend = nil
        pcall(function() backend = cal.backend_name end)
        local selected = true
        pcall(function() selected = cal.selected end)
        if selected ~= false and backend and backend ~= "" then
          local ok_uid, uid = pcall(function() return src:get_uid() end)
          local ok_name, name = pcall(function() return src:get_display_name() end)
          list[#list + 1] = {
            source = src,
            uid = ok_uid and uid or "",
            name = ok_name and name or "Calendar",
            backend = backend,
            email = resolve_parent_name(reg, src),
          }
        end
      end
    end
  end
  return list
end

local function sexp_for_range(start_epoch, end_epoch)
  local function fmt(e) return os.date("!%Y%m%dT%H%M%SZ", e) end
  return string.format(
    '(occur-in-time-range? (make-time "%s") (make-time "%s"))',
    fmt(start_epoch), fmt(end_epoch))
end

function M.calendar_texts(window_start, window_end, opts)
  opts = opts or {}
  ensure_loaded()
  local result = { sources = {}, texts = {}, errors = {} }
  if not (EDataServer and ECal) then return result end
  local ok_reg, reg = pcall(EDataServer.SourceRegistry.new_sync, nil)
  if not ok_reg or not reg then
    result.errors[#result.errors + 1] = "Evolution Data Server unavailable"
    return result
  end
  local sexp = sexp_for_range(window_start, window_end)
  for _, info in ipairs(calendar_sources(reg)) do
    local ok_c, client = pcall(ECal.Client.connect_sync, info.source,
      ECal.ClientSourceType.EVENTS, 4, nil)
    if not ok_c or not client then
      result.errors[#result.errors + 1] = info.name
    else
      if opts.refresh then
        pcall(function() client:refresh_sync(nil) end)
      end
      local ok_q, comps = pcall(function()
        return client:get_object_list_as_comps_sync(sexp, nil)
      end)
      if ok_q and type(comps) == "table" then
        local parts = {}
        for _, comp in ipairs(comps) do
          local ok_ics, ical = pcall(function() return comp:get_icalcomponent() end)
          if ok_ics and ical then
            local ok_text, text = pcall(function() return ical:as_ical_string() end)
            if ok_text and text and text ~= "" then
              if not text:find("BEGIN:VEVENT", 1, true) then
                -- Defensive: wrap a bare VEVENT in a VCALENDAR envelope.
                if text:find("BEGIN:", 1, true) then
                  text = "BEGIN:VCALENDAR\n" .. text .. "\nEND:VCALENDAR\n"
                end
              end
              parts[#parts + 1] = text
            end
          end
        end
        result.sources[#result.sources + 1] = {
          uid = info.uid,
          name = info.name,
          backend = info.backend,
          events = #parts,
        }
        if #parts > 0 then
          result.texts[#result.texts + 1] = {
            account = {
              id = "eds:" .. info.uid,
              name = info.name,
              email = info.email or "",
            },
            ics = table.concat(parts, "\n"),
          }
        end
      else
        result.errors[#result.errors + 1] = info.name
      end
    end
  end
  return result
end

-- ---------------------------------------------------------------------------
-- GOA mail unread counts (IMAP XOAUTH2 / password via curl)
-- ---------------------------------------------------------------------------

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

local function cfg_escape(s)
  s = tostring(s or ""):gsub("[\r\n]", "")
  return s:gsub("\\", "\\\\"):gsub('"', '\\"')
end

local function goa_credentials(obj)
  local oauth = nil
  pcall(function() oauth = obj:get_oauth2_based() end)
  if oauth then
    local ok, token = pcall(function()
      return oauth:call_get_access_token_sync(nil)
    end)
    if ok and token and token ~= "" then
      return "oauth2", tostring(token)
    end
  end
  local pwproxy = nil
  pcall(function() pwproxy = obj:get_password_based() end)
  if pwproxy then
    local ok, pw = pcall(function()
      return pwproxy:call_get_password_sync("", nil)
    end)
    if ok and pw and pw ~= "" then
      return "password", tostring(pw)
    end
  end
  return nil
end

local function fetch_goa_unread(obj, mail, account, force)
  local cache = read_mail_cache()
  local id = "goa:" .. tostring(account.id)
  local entry = cache.accounts[id]
  local now = os.time()
  if not force and entry and (now - (tonumber(entry.updated) or 0)) < 300 then
    return tonumber(entry.unread)
  end
  local host = trim(tostring(proxy_prop(mail, "imap_host", "ImapHost") or ""))
  if host == "" then return entry and tonumber(entry.unread) or nil end
  local supported = proxy_prop(mail, "imap_supported", "ImapSupported")
  if supported == false then return entry and tonumber(entry.unread) or nil end
  local user = trim(tostring(proxy_prop(mail, "imap_user_name", "ImapUserName")
    or proxy_prop(mail, "email_address", "EmailAddress") or ""))
  local use_ssl = proxy_prop(mail, "imap_use_ssl", "ImapUseSsl")
  local use_tls = proxy_prop(mail, "imap_use_tls", "ImapUseTls")
  local scheme = use_ssl == false and "imap" or "imaps"
  local host_part = host
  if scheme == "imap" and use_ssl == false and use_tls == true then
    -- StartTLS on implicit IMAP port is handled by curl when using imap://
    host_part = host
  end
  local url = string.format("%s://%s/INBOX", scheme, host_part)
  local kind, secret = goa_credentials(obj)
  if not kind then return entry and tonumber(entry.unread) or nil end
  ensure_cache()
  local token_file = nil
  local netrc = nil
  local cmd
  if kind == "oauth2" then
    token_file = S.CACHE .. "/calendar/goa-curl." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000, 999999))
    local f = io.open(token_file, "w")
    if not f then return entry and tonumber(entry.unread) or nil end
    f:write('url = "', cfg_escape(url), '"\n')
    if user ~= "" then f:write('user = "', cfg_escape(user), '"\n') end
    f:write('oauth2-bearer = "', cfg_escape(secret), '"\n')
    f:write('request = "SEARCH UNSEEN"\n')
    f:close()
    os.execute("chmod 600 " .. U.shell_quote(token_file))
    cmd = "curl -fsS --max-time 12 --config " .. U.shell_quote(token_file) ..
      " 2>/dev/null"
  else
    netrc = S.CACHE .. "/calendar/goa-mail-netrc." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000, 999999))
    local f = io.open(netrc, "w")
    if not f then return entry and tonumber(entry.unread) or nil end
    f:write("machine " .. host .. " login " .. user .. " password " ..
      tostring(secret):gsub("[\r\n]", "") .. "\n")
    f:close()
    os.execute("chmod 600 " .. U.shell_quote(netrc))
    cmd = "curl -fsS --max-time 12 --netrc-file " .. U.shell_quote(netrc) ..
      " " .. U.shell_quote(url) .. " --request " .. U.shell_quote("SEARCH UNSEEN") ..
      " 2>/dev/null"
  end
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  if token_file then os.remove(token_file) end
  if netrc then os.remove(netrc) end
  if ok and out and out ~= "" then
    local count = parse_search_count(out)
    if count then
      cache.accounts[id] = {
        unread = count,
        updated = now,
        email = account.email,
        provider = account.provider_name,
      }
      write_json_private(M.MAIL_CACHE, cache)
      return count
    end
  end
  return entry and tonumber(entry.unread) or nil
end

function M.mail_summary(opts)
  opts = opts or {}
  local out = {}
  local client = goa_client()
  if not client then return out end
  local ok, objects = pcall(function() return client:get_accounts() end)
  if not ok or type(objects) ~= "table" then return out end
  local cache = read_mail_cache()
  for _, obj in ipairs(objects) do
    local ok_a, account_proxy = pcall(function() return obj:get_account() end)
    local ok_m, mail = pcall(function() return obj:get_mail() end)
    if ok_a and ok_m and account_proxy and mail then
      local mail_disabled = proxy_prop(account_proxy, "mail_disabled", "MailDisabled") == true
      if not mail_disabled then
        local id = "goa:" .. account_id(obj, account_proxy, mail)
        local provider = tostring(proxy_prop(account_proxy, "provider_name", "ProviderName") or "Account")
        local presentation = tostring(proxy_prop(account_proxy, "presentation_identity",
          "PresentationIdentity") or "")
        local email = tostring(proxy_prop(mail, "email_address", "EmailAddress") or presentation)
        local name = trim(tostring(proxy_prop(mail, "name", "Name") or ""))
        if name == "" then name = presentation ~= "" and presentation or email end
        local host = trim(tostring(proxy_prop(mail, "imap_host", "ImapHost") or ""))
        local entry = cache.accounts[id]
        local unread
        if opts.cache_only then
          unread = entry and tonumber(entry.unread) or nil
        else
          local ok_f, val = pcall(fetch_goa_unread, obj, mail,
            { id = account_id(obj, account_proxy, mail), email = email, provider_name = provider },
            opts.force == true)
          if ok_f then unread = val end
        end
        out[#out + 1] = {
          id = id,
          name = name ~= "" and name or provider,
          email = email,
          host = host,
          provider = provider,
          unread = unread,
          error = unread == nil and "Unavailable" or "",
        }
      end
    end
  end
  return out
end

return M
