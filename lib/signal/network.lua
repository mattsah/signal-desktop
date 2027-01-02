-- NetworkManager (nmcli) backend for Signal's floating Wi-Fi dropdown.
local S = require("signal")
local U = require("signal.util")

local M = {}

local trim = U.trim

local function run(cmd)
  local ok, _, out = U.run("LC_ALL=C " .. cmd .. " 2>/dev/null", { log = "/dev/null" })
  return ok, out or ""
end

-- Parse `nmcli -t` output where ':' separates fields and '\' escapes \ or :.
local function parse_terse(line)
  local fields, cur, i = {}, {}, 1
  while i <= #line do
    local c = line:sub(i, i)
    if c == "\\" and i < #line then
      cur[#cur + 1] = line:sub(i + 1, i + 1)
      i = i + 2
    elseif c == ":" then
      fields[#fields + 1] = table.concat(cur)
      cur = {}
      i = i + 1
    else
      cur[#cur + 1] = c
      i = i + 1
    end
  end
  fields[#fields + 1] = table.concat(cur)
  return fields
end

function M.available()
  return U.which("nmcli") ~= nil
end

local function read_pipe(p)
  if not p then return "" end
  local out = p:read("*a") or ""
  p:close()
  return out
end

local function parse_status(radio, devs, wifi_list)
  local st = {
    available = true,
    enabled = false, hw_enabled = true,
    ssid = "", device = "", state = "unavailable",
    connection = "",
  }
  local line = ((radio or ""):gmatch("[^\n]+")() or "")
  local f = parse_terse(line)
  st.enabled = trim(f[1]) == "enabled"
  st.hw_enabled = trim(f[2]) ~= "disabled"

  for l in ((devs or "") .. "\n"):gmatch("(.-)\n") do
    if l ~= "" then
      local d = parse_terse(l)
      if trim(d[2]) == "wifi" then
        st.device = trim(d[1])
        st.state = trim(d[3])
        st.connection = trim(d[4] or "")
        break
      end
    end
  end
  if st.enabled then
    for l in ((wifi_list or "") .. "\n"):gmatch("(.-)\n") do
      if l ~= "" then
        local f2 = parse_terse(l)
        local ssid = trim(f2[2] or "")
        if trim(f2[1]) == "*" and ssid ~= "" then
          st.ssid = ssid
          break
        end
      end
    end
    if st.ssid == "" and st.connection ~= "" then st.ssid = st.connection end
  end
  return st
end

local function parse_saved_connections(listing)
  local out = {}
  for line in ((listing or "") .. "\n"):gmatch("(.-)\n") do
    if line ~= "" then
      local f = parse_terse(line)
      local name, typ = trim(f[1]), trim(f[2])
      if typ == "802-11-wireless" and name ~= "" then
        out[name] = name
      end
    end
  end
  return out
end

local function parse_network_listing(listing, st, saved)
  local by_ssid = {}
  for line in ((listing or "") .. "\n"):gmatch("(.-)\n") do
    if line ~= "" then
      local f = parse_terse(line)
      local in_use = trim(f[1]) == "*"
      local ssid = f[2] or ""
      local signal = tonumber(trim(f[3])) or 0
      local security = trim(f[4] or "")
      local bssid = trim(f[5] or "")
      if ssid ~= "" then
        local prev = by_ssid[ssid]
        if not prev or in_use or signal > prev.signal then
          local saved_name = saved[ssid]
          by_ssid[ssid] = {
            ssid = ssid,
            signal = signal,
            security = security,
            secured = security ~= "",
            bssid = bssid,
            active = in_use or (st.ssid ~= "" and ssid == st.ssid),
            saved = saved_name ~= nil,
            saved_name = saved_name,
          }
        end
      end
    end
  end
  local list = {}
  for _, n in pairs(by_ssid) do list[#list + 1] = n end
  table.sort(list, function(a, b)
    if a.active ~= b.active then return a.active end
    if a.signal ~= b.signal then return a.signal > b.signal end
    return a.ssid:lower() < b.ssid:lower()
  end)
  return list
end

function M.status()
  local st = {
    available = M.available(),
    enabled = false, hw_enabled = true,
    ssid = "", device = "", state = "unavailable",
    connection = "",
  }
  if not st.available then return st end
  local p_radio = io.popen("LC_ALL=C nmcli -t -f WIFI,WIFI-HW radio 2>/dev/null", "r")
  local p_devs = io.popen("LC_ALL=C nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status 2>/dev/null", "r")
  local p_list = io.popen("LC_ALL=C nmcli -t -f IN-USE,SSID device wifi list --rescan no 2>/dev/null", "r")
  local radio = read_pipe(p_radio)
  local devs = read_pipe(p_devs)
  local list = read_pipe(p_list)
  return parse_status(radio, devs, list)
end

function M.rescan()
  if not M.available() then return false end
  return run("nmcli device wifi rescan")
end

function M.rescan_async()
  if not M.available() then return false end
  local nmcli = U.which("nmcli")
  if not nmcli then return false end
  U.spawn_detached(U.shell_quote(nmcli) .. " device wifi rescan")
  return true
end

function M.set_wifi(enabled)
  if not M.available() then return false, "nmcli is not installed" end
  local ok, out = run("nmcli radio wifi " .. (enabled and "on" or "off"))
  if not ok then return false, trim(out) end
  return true
end

local parse_connections_listing
local active_ethernet_from_list

local function open_cmd(cmd)
  return io.popen("LC_ALL=C " .. cmd .. " 2>/dev/null", "r")
end

-- Start the concurrent nmcli queries now and parse them later. The CLI calls
-- this before loading the GTK GUI so the commands run while lua-lgi/GTK import;
-- the dropdown can then paint populated on its first frame.
function M.snapshot_begin(opts)
  opts = opts or {}
  local base = {
    available = M.available(),
    enabled = false, hw_enabled = true,
    ssid = "", device = "", state = "unavailable",
    connection = "",
  }
  if not base.available then
    return { unavailable = true, status = base }
  end
  local handles = {
    radio = open_cmd("nmcli -t -f WIFI,WIFI-HW radio"),
    devs = open_cmd("nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status"),
    list = open_cmd("nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY,BSSID device wifi list --rescan no"),
    conns = open_cmd("nmcli -t -f NAME,TYPE connection show"),
  }
  if opts.wired then
    handles.eth = open_cmd("nmcli -t -f NAME,UUID,TYPE,DEVICE,ACTIVE,AUTOCONNECT connection show")
  end
  return { handles = handles, wired = opts.wired == true }
end

function M.snapshot_close(prefetch)
  if not prefetch or not prefetch.handles then return end
  for _, p in pairs(prefetch.handles) do
    if p then p:close() end
  end
  prefetch.handles = {}
end

function M.snapshot_finish(prefetch)
  if not prefetch or prefetch.unavailable then
    return {}, prefetch and prefetch.status or {
      available = false, enabled = false, hw_enabled = true,
      ssid = "", device = "", state = "unavailable", connection = "",
    }, nil
  end
  local h = prefetch.handles or {}
  prefetch.handles = {}
  local radio = read_pipe(h.radio)
  local devs = read_pipe(h.devs)
  local listing = read_pipe(h.list)
  local conns = read_pipe(h.conns)
  local eth_listing = read_pipe(h.eth)
  local st = parse_status(radio, devs, listing)
  local networks = {}
  if st.enabled then
    local saved = parse_saved_connections(conns)
    networks = parse_network_listing(listing, st, saved)
  end
  local wired = nil
  if prefetch.wired then
    wired = active_ethernet_from_list(parse_connections_listing(eth_listing))
  end
  return networks, st, wired
end

-- Returns networks sorted active-first then strongest-first, deduplicated by
-- SSID. All nmcli queries run concurrently in one backend round-trip.
function M.snapshot()
  local networks, st = M.snapshot_finish(M.snapshot_begin())
  return networks, st
end

function M.snapshot_with_wired()
  return M.snapshot_finish(M.snapshot_begin({ wired = true }))
end

function M.networks()
  return M.snapshot()
end

-- Private temp file for nmcli --ask / passwd-file without exposing the
-- password in the process command line.
function M.write_secret(password, kind)
  local dir = os.getenv("XDG_RUNTIME_DIR") or S.CACHE
  local path = dir .. "/signal-de-wifi-secret"
  U.mkdir(dir)
  os.execute("install -m 600 /dev/null " .. U.shell_quote(path) ..
    " >/dev/null 2>&1")
  local content
  if kind == "passwd-file" then
    content = "802-11-wireless-security.psk:" .. tostring(password or "") .. "\n"
  else
    content = tostring(password or "") .. "\n"
  end
  local f = io.open(path, "w")
  if not f then return nil end
  f:write(content)
  f:close()
  os.execute("chmod 600 " .. U.shell_quote(path) .. " 2>/dev/null")
  return path
end

function M.connect_command(ssid, saved_name, secret_file, use_ask)
  local q = U.shell_quote
  if saved_name and saved_name ~= "" then
    local cmd = "nmcli -w 25 connection up id " .. q(saved_name)
    if secret_file and secret_file ~= "" then
      cmd = cmd .. " passwd-file " .. q(secret_file)
    end
    return cmd
  end
  local cmd = "nmcli -w 25 --ask device wifi connect " .. q(ssid)
  if secret_file and secret_file ~= "" and use_ask then
    cmd = cmd .. " < " .. q(secret_file)
  end
  return cmd
end

function M.cleanup_secret()
  local dir = os.getenv("XDG_RUNTIME_DIR") or S.CACHE
  os.remove(dir .. "/signal-de-wifi-secret")
end

-- ---------------------------------------------------------------------------
-- Network Connections manager
-- ---------------------------------------------------------------------------

local TYPE_LABELS = {
  ["802-11-wireless"] = "Wi-Fi",
  ["802-3-ethernet"] = "Ethernet",
  ["802-11-wireless-security"] = "Wi-Fi security",
  vpn = "VPN",
  wireguard = "WireGuard",
  bridge = "Bridge",
  bond = "Bond",
  vlan = "VLAN",
  loopback = "Loopback",
  tun = "Tunnel",
  bluetooth = "Bluetooth",
  gsm = "Mobile",
  cdma = "Mobile",
}

function M.type_label(typ)
  typ = trim(typ)
  return TYPE_LABELS[typ] or (typ ~= "" and typ or "Connection")
end

-- Group saved connections for Settings: internal virtual interfaces (bridges,
-- bonds, VLANs, tunnels, VPNs, etc.), wireless devices, and Ethernet devices.
local CONNECTION_GROUPS = {
  internal = { label = "Internal interfaces", order = 1 },
  wireless = { label = "Wireless devices", order = 2 },
  ethernet = { label = "Ethernet devices", order = 3 },
}

function M.connection_group(conn)
  local typ = trim((type(conn) == "table" and (conn.type_name or conn.type)) or "")
  local id = "internal"
  if typ == "802-11-wireless" or typ == "bluetooth" or typ == "gsm" or typ == "cdma" then
    id = "wireless"
  elseif typ == "802-3-ethernet" then
    id = "ethernet"
  end
  local group = CONNECTION_GROUPS[id]
  return id, group.label, group.order
end

parse_connections_listing = function(listing)
  local list = {}
  for line in ((listing or "") .. "\n"):gmatch("(.-)\n") do
    if line ~= "" then
      local f = parse_terse(line)
      local name = trim(f[1])
      local uuid = trim(f[2])
      local typ = trim(f[3])
      local device = trim(f[4] or "")
      local active = trim(f[5] or "") == "yes"
      local autoconnect = trim(f[6] or "") == "yes"
      if uuid ~= "" and typ ~= "loopback" and not (name == "lo" and device == "lo") then
        list[#list + 1] = {
          name = name,
          uuid = uuid,
          type_name = typ,
          type_label = M.type_label(typ),
          device = device,
          active = active,
          autoconnect = autoconnect,
        }
      end
    end
  end
  table.sort(list, function(a, b)
    if a.active ~= b.active then return a.active end
    return a.name:lower() < b.name:lower()
  end)
  return list
end

function M.connections()
  local list = {}
  local st = { available = M.available() }
  if not st.available then return list, st end
  local ok, listing = run("nmcli -t -f NAME,UUID,TYPE,DEVICE,ACTIVE,AUTOCONNECT connection show")
  if not ok then return list, st end
  return parse_connections_listing(listing), st
end

local function indexed_values(fields, prefix)
  local items = {}
  for key, value in pairs(fields) do
    local idx = key:match("^" .. prefix:gsub("%.", "%%.") .. "%[(%d+)%]$")
    if idx and value ~= "" then
      items[#items + 1] = { n = tonumber(idx) or 0, value = value }
    end
  end
  table.sort(items, function(a, b) return a.n < b.n end)
  local out = {}
  for _, item in ipairs(items) do out[#out + 1] = item.value end
  return table.concat(out, ", ")
end

function M.connection_details(uuid)
  local out = { fields = {} }
  if not uuid or uuid == "" then return out end
  local ok, text = run("nmcli -t connection show uuid " .. U.shell_quote(uuid))
  if not ok then return out end
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local key, value = line:match("^([^:]+):(.*)$")
    if key then out.fields[key] = value end
  end
  local f = out.fields
  out.id = f["connection.id"] or ""
  out.uuid = f["connection.uuid"] or uuid
  out.type_name = f["connection.type"] or ""
  out.type_label = M.type_label(out.type_name)
  out.interface_name = f["connection.interface-name"] or ""
  out.device = f["GENERAL.DEVICES"] or out.interface_name
  out.state = f["GENERAL.STATE"] or ""
  out.active = out.state:lower():match("activated") ~= nil
  out.autoconnect = f["connection.autoconnect"] == "yes"
  out.ipv4_method = f["ipv4.method"] or "auto"
  local configured_addresses = trim(f["ipv4.addresses"] or "")
  local configured_gateway = trim(f["ipv4.gateway"] or "")
  local configured_dns = trim(f["ipv4.dns"] or "")
  out.configured_addresses = configured_addresses
  out.configured_gateway = configured_gateway
  out.configured_dns = configured_dns
  out.ipv4_addresses = indexed_values(f, "IP4.ADDRESS")
  if out.ipv4_addresses == "" then out.ipv4_addresses = configured_addresses end
  out.ipv4_gateway = trim(f["IP4.GATEWAY"] or "")
  if out.ipv4_gateway == "" then out.ipv4_gateway = configured_gateway end
  out.ipv4_dns = indexed_values(f, "IP4.DNS")
  if out.ipv4_dns == "" then out.ipv4_dns = configured_dns end
  out.ip4_addresses = out.ipv4_addresses
  out.ip4_gateway = out.ipv4_gateway
  out.ip4_dns = out.ipv4_dns
  return out
end

active_ethernet_from_list = function(list)
  for _, conn in ipairs(list or {}) do
    if conn.active and conn.type_name == "802-3-ethernet" then
      local d = M.connection_details(conn.uuid)
      return {
        name = conn.name,
        device = (d.device and d.device ~= "" and d.device)
          or (d.interface_name and d.interface_name ~= "" and d.interface_name)
          or conn.device or "",
        ipv4_addresses = d.ipv4_addresses or "",
        ipv4_gateway = d.ipv4_gateway or "",
        ipv4_dns = d.ipv4_dns or "",
      }
    end
  end
  return nil
end

-- The active ethernet connection providing connectivity (if any), with its
-- IPv4 details, for the network dropdown's wired summary. Returns nil when no
-- ethernet connection is active.
function M.active_ethernet()
  local list, st = M.connections()
  if not st.available then return nil end
  return active_ethernet_from_list(list)
end

function M.activate_command(conn)
  if type(conn) == "table" then
    if conn.device and conn.device ~= "" then
      return "nmcli -w 25 connection up uuid " .. U.shell_quote(conn.uuid)
    end
    return "nmcli -w 25 connection up uuid " .. U.shell_quote(conn.uuid)
  end
  return "nmcli -w 25 connection up uuid " .. U.shell_quote(conn)
end

function M.deactivate(conn)
  local uuid = type(conn) == "table" and conn.uuid or conn
  local ok, out = run("timeout 15 nmcli connection down uuid " .. U.shell_quote(uuid))
  if ok then return true end
  return false, trim(out)
end

function M.delete_connection(conn)
  local uuid = type(conn) == "table" and conn.uuid or conn
  local ok, out = run("timeout 15 nmcli connection delete uuid " .. U.shell_quote(uuid))
  if ok then return true end
  return false, trim(out)
end

function M.set_autoconnect(conn, enabled)
  local uuid = type(conn) == "table" and conn.uuid or conn
  local ok, out = run("timeout 15 nmcli connection modify uuid " .. U.shell_quote(uuid) ..
    " connection.autoconnect " .. (enabled and "yes" or "no"))
  if ok then return true end
  return false, trim(out)
end

function M.modify_connection(uuid, opts)
  if not uuid or uuid == "" then return false, "missing connection UUID" end
  opts = opts or {}
  local q = U.shell_quote
  local args = { "timeout 15 nmcli connection modify uuid " .. q(uuid) }
  local name = trim(opts.name or "")
  if name ~= "" then
    args[#args + 1] = "connection.id " .. q(name)
  end
  args[#args + 1] = "connection.autoconnect " .. (opts.autoconnect and "yes" or "no")
  local method = opts.ipv4_method == "manual" and "manual" or "auto"
  args[#args + 1] = "ipv4.method " .. method
  if method == "manual" then
    args[#args + 1] = "ipv4.addresses " .. q(trim(opts.ipv4_addresses or ""))
    args[#args + 1] = "ipv4.gateway " .. q(trim(opts.ipv4_gateway or ""))
    args[#args + 1] = "ipv4.dns " .. q(trim(opts.ipv4_dns or ""))
  else
    args[#args + 1] = "ipv4.addresses " .. q("")
    args[#args + 1] = "ipv4.gateway " .. q("")
    args[#args + 1] = "ipv4.dns " .. q("")
  end
  local ok, out = run(table.concat(args, " "))
  if ok then return true end
  local msg = trim(out)
  if msg == "" then msg = "nmcli connection modify failed" end
  return false, msg
end

-- Exposed for parser regression tests against captured nmcli output.
M.parse_terse = parse_terse
M.parse_status = parse_status
M.parse_saved_connections = parse_saved_connections
M.parse_network_listing = parse_network_listing

return M
