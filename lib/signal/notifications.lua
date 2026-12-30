-- Desktop notification engine: calendar event reminders and low-battery
-- alerts, backed by ~/.config/signal-de/theme.conf notification preferences.
local S = require("signal")
local U = require("signal.util")
local JSON = require("signal.json")
local Battery = require("signal.battery")

local M = {}

M.STATE_FILE = S.CACHE .. "/notifications-state.json"
M.PID_FILE = S.CACHE .. "/ui/notifications.pid"
M.LOG_FILE = S.LOGS .. "/notifications.log"

-- Persistent-condition alerts repeat after a meaningful interval; one-shot
-- session alerts (build drift, available updates, reboot notice) re-arm only
-- on the next login session.
M.REPEAT_SECONDS = {
  battery_low = 3600,
  filesystem = 6 * 3600,
  inode = 6 * 3600,
  memory = 6 * 3600,
  thermal = 6 * 3600,
}

function M.session_key()
  local sid = os.getenv("XDG_SESSION_ID") or ""
  local boot = U.trim(U.read("/proc/sys/kernel/random/boot_id") or "")
  return sid .. ":" .. boot
end

function M.dnd_enabled()
  if os.getenv("SIGNAL_NOTIFICATIONS_IGNORE_DND") == "1" then return false end
  local ok, Quick = pcall(require, "signal.quick")
  if not ok or type(Quick) ~= "table" or not Quick.dnd_available then
    return false
  end
  local available_ok, available = pcall(Quick.dnd_available)
  if not available_ok or not available then return false end
  local enabled_ok, enabled = pcall(Quick.dnd_enabled)
  return enabled_ok and enabled == true
end

local function own_pid()
  local stat = U.read("/proc/self/stat") or ""
  return tonumber(stat:match("^(%d+)")) or 0
end

local function proc_cmdline(pid)
  local raw = U.read("/proc/" .. tostring(pid) .. "/cmdline") or ""
  return raw:gsub("%z", " ")
end

local function pid_alive(pid)
  pid = tonumber(pid)
  if not pid then return false end
  local stat = U.read("/proc/" .. tostring(pid) .. "/stat")
  if not stat then return false end
  local state = stat:match("^%d+ %(.*%) (%a)")
  if not state or state == "Z" then return false end
  local cmd = proc_cmdline(pid)
  return cmd:find("signal-de-notifications", 1, true) ~= nil and
    cmd:find("--daemon", 1, true) ~= nil
end

local function existing_daemon()
  local pid = tonumber((U.read(M.PID_FILE) or ""):match("^%s*(%d+)"))
  if pid and pid ~= own_pid() and pid_alive(pid) then return pid end
  return nil
end

local function session_socket()
  local sock = os.getenv("NIRI_SOCKET") or ""
  return sock ~= "" and sock or nil
end

local function session_alive(sock)
  if not sock then return true end
  local ok = os.execute("test -S " .. U.shell_quote(sock) .. " 2>/dev/null")
  return ok == true or ok == 0
end

local function log_line(text)
  U.mkdir(S.LOGS)
  local f = io.open(M.LOG_FILE, "a")
  if f then
    f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(text) .. "\n")
    f:close()
  end
end

local function file_mtime(path)
  local p = io.popen("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null")
  local value = p and tonumber((p:read("*l") or "")) or 0
  if p then p:close() end
  return value
end

local function format_bytes(bytes)
  bytes = tonumber(bytes) or 0
  if bytes >= 1024 * 1024 * 1024 then
    return string.format("%.1f GB", bytes / (1024 * 1024 * 1024))
  end
  if bytes >= 1024 * 1024 then
    return string.format("%.1f MB", bytes / (1024 * 1024))
  end
  if bytes >= 1024 then return string.format("%.0f kB", bytes / 1024) end
  return string.format("%d B", bytes)
end

local function format_kb(kb)
  return format_bytes((tonumber(kb) or 0) * 1024)
end

local function clamp_percent(value, default)
  local n = tonumber(value) or default
  return math.max(1, math.min(100, math.floor(n)))
end

function M.settings(raw)
  raw = raw or require("signal.theme").load_raw()
  local lead = tonumber(raw.notifications_calendar_lead) or 15
  local thermal = tonumber(raw.notifications_thermal_threshold) or 90
  return {
    calendar_enabled = raw.notifications_calendar ~= "off",
    calendar_lead = math.max(1, math.floor(lead)),
    battery_enabled = raw.notifications_battery ~= "off",
    battery_threshold =
      clamp_percent(raw.notifications_battery_threshold, 20),
    battery_full_enabled = raw.notifications_battery_full ~= "off",
    filesystem_enabled = raw.notifications_filesystem ~= "off",
    filesystem_threshold =
      clamp_percent(raw.notifications_filesystem_threshold, 90),
    filesystem_inode_threshold =
      clamp_percent(raw.notifications_filesystem_inode_threshold, 90),
    memory_enabled = raw.notifications_memory ~= "off",
    memory_threshold = clamp_percent(raw.notifications_memory_threshold, 90),
    thermal_enabled = raw.notifications_thermal ~= "off",
    thermal_threshold = math.max(30, math.min(120, math.floor(thermal))),
    updates_enabled = raw.notifications_updates ~= "off",
    reboot_enabled = raw.notifications_reboot ~= "off",
    build_enabled = raw.notifications_build ~= "off",
  }
end

function M.load_state()
  local state = {
    calendar_notified = {},
    battery_low_notified = false,
    battery_low_notified_at = nil,
    battery_full_notified = false,
    filesystem_notified = {},
    inode_notified = {},
    memory_notified = false,
    memory_notified_at = nil,
    memory_high_since = nil,
    thermal_notified = false,
    thermal_notified_at = nil,
    thermal_high_since = nil,
    update_notified_head = nil,
    update_notified_session = nil,
    reboot_notified = false,
    reboot_notified_session = nil,
    build_notified_session = nil,
  }
  local text = U.read(M.STATE_FILE)
  if not text or text == "" then return state end
  local ok, data = pcall(JSON.decode, text)
  if not ok or type(data) ~= "table" then return state end
  for _, key in ipairs({ "calendar_notified", "filesystem_notified",
                         "inode_notified" }) do
    if type(data[key]) == "table" then state[key] = data[key] end
  end
  for _, key in ipairs({ "battery_low_notified", "battery_full_notified",
                         "memory_notified", "thermal_notified",
                         "reboot_notified" }) do
    state[key] = data[key] == true
  end
  state.battery_low_notified_at = tonumber(data.battery_low_notified_at)
  state.memory_notified_at = tonumber(data.memory_notified_at)
  state.thermal_notified_at = tonumber(data.thermal_notified_at)
  state.memory_high_since = tonumber(data.memory_high_since)
  state.thermal_high_since = tonumber(data.thermal_high_since)
  state.update_notified_head = data.update_notified_head
  state.update_notified_session = data.update_notified_session
  state.reboot_notified_session = data.reboot_notified_session
  state.build_notified_session = data.build_notified_session
  return state
end

function M.save_state(state)
  state = state or {}
  U.mkdir(S.CACHE)
  local tmp = M.STATE_FILE .. ".tmp." .. tostring(own_pid())
  local ok = U.write(tmp, JSON.encode(state) .. "\n")
  if not ok then return false end
  local renamed = os.rename(tmp, M.STATE_FILE)
  if not renamed then
    os.remove(tmp)
    return false
  end
  return true
end

function M.send(title, body, opts)
  opts = opts or {}
  local bin = U.which("notify-send")
  if not bin then return false end
  local parts = { U.shell_quote(bin) }
  if opts.app_name and opts.app_name ~= "" then
    parts[#parts + 1] = "--app-name=" .. U.shell_quote(opts.app_name)
  end
  if opts.icon and opts.icon ~= "" then
    parts[#parts + 1] = "--icon=" .. U.shell_quote(opts.icon)
  end
  if opts.urgency and opts.urgency ~= "" then
    parts[#parts + 1] = "--urgency=" .. U.shell_quote(opts.urgency)
  end
  parts[#parts + 1] = "--"
  parts[#parts + 1] = U.shell_quote(title or "Signal")
  if body and body ~= "" then parts[#parts + 1] = U.shell_quote(body) end
  local ok = U.run(table.concat(parts, " ") .. " >/dev/null 2>&1",
    { log = "/dev/null" })
  return ok
end

function M.calendar_trigger(event, lead_seconds)
  local start = tonumber(event and event.start)
  if not start then return nil end
  if event.all_day then
    local t = os.date("*t", start)
    local midnight = os.time({
      year = t.year, month = t.month, day = t.day, hour = 0, min = 0, sec = 0,
    })
    -- All-day events remind at 09:00 local time the day before.
    return midnight - 15 * 3600
  end
  return start - (tonumber(lead_seconds) or 0)
end

function M.event_key(event)
  return table.concat({
    tostring(event.account_id or ""),
    tostring(event.uid or ""),
    tostring(event.start or ""),
    tostring(event.summary or ""),
  }, "|")
end

function M.due_calendar_events(events, now, lead_seconds, notified)
  local due = {}
  for _, event in ipairs(events or {}) do
    local start = tonumber(event.start)
    if start and start > now then
      local trigger = M.calendar_trigger(event, lead_seconds)
      if trigger and trigger <= now then
        local key = M.event_key(event)
        if not (notified and notified[key]) then
          due[#due + 1] = { event = event, key = key }
        end
      end
    end
  end
  return due
end

function M.format_calendar_event(event, raw)
  local DT = require("signal.datetime")
  local when
  if event.all_day then
    when = "All day · " .. DT.format_date_long(raw, event.start)
  else
    when = DT.format_date_short(raw, event.start) .. " · " ..
      DT.format_time(raw, event.start)
  end
  local parts = { when }
  if event.location and event.location ~= "" then
    parts[#parts + 1] = event.location
  end
  local title = (event.summary and event.summary ~= "") and event.summary
    or "Calendar event"
  return title, table.concat(parts, " · ")
end

function M.check_calendar(now, settings, state, opts)
  opts = opts or {}
  if not settings.calendar_enabled then return 0 end
  state.calendar_notified = state.calendar_notified or {}
  local cutoff = now - 7 * 86400
  for key, at in pairs(state.calendar_notified) do
    if type(at) ~= "number" or at < cutoff then
      state.calendar_notified[key] = nil
    end
  end
  local events = opts.events
  if events == nil then
    local ok, list = pcall(function()
      return require("signal.calendar").upcoming({
        cache_only = true, now = now, days = 2,
      })
    end)
    events = ok and type(list) == "table" and list or {}
  end
  local raw = opts.raw or require("signal.theme").load_raw()
  local due = M.due_calendar_events(events, now,
    settings.calendar_lead * 60, state.calendar_notified)
  local send = opts.send or M.send
  local sent = 0
  for _, item in ipairs(due) do
    local title, body = M.format_calendar_event(item.event, raw)
    local ok = send(title, body, {
      app_name = "Signal Calendar", icon = "x-office-calendar",
      urgency = "normal",
    })
    if ok then
      state.calendar_notified[item.key] = now
      sent = sent + 1
    end
  end
  return sent
end

function M.battery_decision(summary, threshold, already_notified)
  if not summary then return false, already_notified, nil end
  local pct = tonumber(summary.capacity) or 0
  if summary.discharging and pct <= threshold then
    local body = tostring(pct) .. "% remaining"
    if summary.eta_seconds then
      local eta = Battery.format_duration(summary.eta_seconds)
      if eta then body = body .. " · " .. eta .. " left" end
    end
    if already_notified then return false, true, body end
    return true, true, body
  end
  if summary.charging or summary.full or pct >= threshold + 5 then
    return false, false, nil
  end
  return false, already_notified, nil
end

function M.battery_full_decision(summary, already_notified)
  if not summary then return false, already_notified, nil end
  local pct = tonumber(summary.capacity) or 0
  local full = summary.full == true or
    (summary.plugged and pct >= 100)
  if full then
    if already_notified then return false, true, nil end
    return true, true, "Battery is fully charged"
  end
  if not summary.plugged or pct <= 95 then
    return false, false, nil
  end
  return false, already_notified, nil
end

function M.check_battery(now, settings, state, opts)
  opts = opts or {}
  if not settings.battery_enabled and not settings.battery_full_enabled then
    return false
  end
  local summary = opts.summary
  if summary == nil then
    local list = opts.batteries or Battery.batteries()
    summary = Battery.summary(list)
  end
  if not summary then return false end
  local send = opts.send or M.send
  local sent = false
  if settings.battery_enabled then
    local was = state.battery_low_notified == true
    local old_at = state.battery_low_notified_at
    local notify, next_flag, body =
      M.battery_decision(summary, settings.battery_threshold, was)
    local repeat_due = was and next_flag and
      (not old_at or now - old_at >= M.REPEAT_SECONDS.battery_low)
    state.battery_low_notified = next_flag
    if not next_flag then state.battery_low_notified_at = nil end
    if notify or repeat_due then
      local ok = send("Battery low", body, {
        app_name = "Signal", icon = "battery-caution", urgency = "normal",
      })
      if ok then
        state.battery_low_notified_at = now
        sent = true
      else
        state.battery_low_notified = was
        state.battery_low_notified_at = old_at
      end
    end
  end
  if settings.battery_full_enabled then
    local was = state.battery_full_notified == true
    local notify, next_flag, body =
      M.battery_full_decision(summary, was)
    state.battery_full_notified = next_flag
    if notify then
      local ok = send("Battery full", body, {
        app_name = "Signal", icon = "battery-full", urgency = "normal",
      })
      if ok then
        sent = true
      else
        state.battery_full_notified = was
      end
    end
  end
  return sent
end

local FS_TYPES = {
  ext2 = true, ext3 = true, ext4 = true, xfs = true, btrfs = true,
  f2fs = true, jfs = true, reiserfs = true, zfs = true,
  vfat = true, exfat = true, ntfs = true, ntfs3 = true, fuseblk = true,
}

function M.parse_filesystems(text)
  local out, seen = {}, {}
  for line in (text or ""):gmatch("[^\n]+") do
    local dev, fstype, size, used, avail, cap, mount =
      line:match("^(%S+)%s+(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%%%s+(.+)$")
    if dev and mount then
      size = tonumber(size)
      if FS_TYPES[fstype:lower()] and size and size > 0 then
        mount = U.trim(mount)
        if not seen[mount] then
          seen[mount] = true
          out[#out + 1] = {
            device = dev,
            fstype = fstype,
            size = size,
            used = tonumber(used) or 0,
            avail = tonumber(avail) or 0,
            percent = tonumber(cap) or 0,
            mountpoint = mount,
          }
        end
      end
    end
  end
  return out
end

function M.parse_inodes(text)
  local out = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local dev, fstype, total, used, avail, cap, mount =
      line:match("^(%S+)%s+(%S+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)%%%s+(.+)$")
    if dev and mount and FS_TYPES[fstype:lower()] then
      total = tonumber(total)
      if total and total > 0 then
        mount = U.trim(mount)
        out[mount] = {
          inodes_total = total,
          inodes_used = tonumber(used) or 0,
          inodes_avail = tonumber(avail) or 0,
          inode_percent = tonumber(cap) or 0,
        }
      end
    end
  end
  return out
end

function M.filesystems()
  local bin = os.getenv("SIGNAL_DF_BIN")
  if bin == nil or bin == "" then
    bin = U.which("df") or "/bin/df"
  end
  local ok, _, out = U.run(
    U.shell_quote(bin) .. " -P -T -l -B1 2>/dev/null", { log = "/dev/null" })
  if not ok then return {} end
  local list = M.parse_filesystems(out)
  local ok_i, _, inode_out = U.run(
    U.shell_quote(bin) .. " -P -T -l -i 2>/dev/null", { log = "/dev/null" })
  if ok_i then
    local inodes = M.parse_inodes(inode_out)
    for _, fs in ipairs(list) do
      local info = inodes[fs.mountpoint]
      if info then
        fs.inodes_total = info.inodes_total
        fs.inodes_used = info.inodes_used
        fs.inodes_avail = info.inodes_avail
        fs.inode_percent = info.inode_percent
      end
    end
  end
  return list
end

function M.filesystem_decision(fs, threshold, already_notified)
  if not fs then return false, already_notified, nil end
  local pct = tonumber(fs.percent) or 0
  if pct >= threshold then
    local body = string.format("%s is %d%% full",
      tostring(fs.mountpoint or "filesystem"), math.floor(pct + 0.5))
    if fs.avail and fs.avail > 0 then
      body = body .. " · " .. format_bytes(fs.avail) .. " free"
    end
    if already_notified then return false, true, body end
    return true, true, body
  end
  if pct <= math.max(0, threshold - 5) then
    return false, false, nil
  end
  return false, already_notified, nil
end

function M.inode_decision(fs, threshold, already_notified)
  if not fs or not fs.inode_percent then
    return false, already_notified, nil
  end
  local pct = tonumber(fs.inode_percent) or 0
  if pct >= threshold then
    local body = string.format("%s is %d%% inodes used",
      tostring(fs.mountpoint or "filesystem"), math.floor(pct + 0.5))
    if fs.inodes_avail and fs.inodes_avail > 0 then
      body = body .. " · " .. tostring(fs.inodes_avail) .. " free"
    end
    if already_notified then return false, true, body end
    return true, true, body
  end
  if pct <= math.max(0, threshold - 5) then
    return false, false, nil
  end
  return false, already_notified, nil
end

function M.check_filesystem(now, settings, state, opts)
  opts = opts or {}
  if not settings.filesystem_enabled then return 0 end
  state.filesystem_notified = state.filesystem_notified or {}
  state.inode_notified = state.inode_notified or {}
  local list = opts.filesystems or M.filesystems()
  local present = {}
  local send = opts.send or M.send
  local sent = 0
  local function last_time(value)
    if type(value) == "number" then return value end
    if value == true then return 0 end
    return nil
  end
  local function check_mount(fs, notified, decision, threshold, active_value,
                             repeat_seconds, title, icon)
    local mount = fs.mountpoint
    local old = notified[mount]
    local last = last_time(old)
    local was = last ~= nil
    local notify, next_flag, body = decision(fs, threshold, was)
    local repeat_due = was and next_flag and
      fs[active_value] >= threshold and
      (not last or now - last >= repeat_seconds)
    if not next_flag then
      notified[mount] = nil
    elseif not was then
      notified[mount] = nil
    end
    if notify or repeat_due then
      local ok = send(title, body, {
        app_name = "Signal", icon = icon, urgency = "normal",
      })
      if ok then
        notified[mount] = now
        sent = sent + 1
      else
        notified[mount] = old
      end
    elseif was and next_flag then
      notified[mount] = old ~= false and old or true
    end
  end
  for _, fs in ipairs(list) do
    local mount = fs.mountpoint
    if mount and not present[mount] then
      present[mount] = true
      check_mount(fs, state.filesystem_notified, M.filesystem_decision,
        settings.filesystem_threshold, "percent",
        M.REPEAT_SECONDS.filesystem, "Low disk space", "drive-harddisk")
      if fs.inode_percent then
        check_mount(fs, state.inode_notified, M.inode_decision,
          settings.filesystem_inode_threshold, "inode_percent",
          M.REPEAT_SECONDS.inode, "Low disk inodes", "drive-harddisk")
      end
    end
  end
  for _, map in ipairs({ state.filesystem_notified, state.inode_notified }) do
    for mount in pairs(map) do
      if not present[mount] then map[mount] = nil end
    end
  end
  return sent
end

function M.parse_meminfo(text)
  local values = {}
  for line in (text or ""):gmatch("[^\n]+") do
    local key, value = line:match("^(%w+):%s+(%d+)%s*kB")
    if key then values[key] = tonumber(value) end
  end
  local total = values.MemTotal
  if not total or total <= 0 then return nil end
  local available = values.MemAvailable
  if not available then available = values.MemFree or 0 end
  available = math.max(0, math.min(total, available))
  local swap_total = values.SwapTotal or 0
  local swap_free = values.SwapFree or 0
  local swap_used = math.max(0, swap_total - swap_free)
  return {
    total_kb = total,
    available_kb = available,
    used_kb = total - available,
    used_percent = (total - available) / total * 100,
    swap_total_kb = swap_total,
    swap_used_kb = swap_used,
    swap_used_percent = swap_total > 0 and (swap_used / swap_total * 100) or 0,
  }
end

function M.memory_info()
  local path = os.getenv("SIGNAL_MEMINFO_PATH")
  if not path or path == "" then path = "/proc/meminfo" end
  return M.parse_meminfo(U.read(path))
end

function M.sustained_decision(value, threshold, notified, since, now,
                              duration, hysteresis)
  value = tonumber(value) or 0
  notified = notified == true
  since = tonumber(since)
  duration = tonumber(duration) or 0
  hysteresis = tonumber(hysteresis) or 0
  if value >= threshold then
    if notified then return false, true, since end
    since = since or now
    if now - since >= duration then
      return true, true, since
    end
    return false, false, since
  end
  if value <= math.max(0, threshold - hysteresis) then
    return false, false, nil
  end
  return false, notified, nil
end

function M.check_memory(now, settings, state, opts)
  opts = opts or {}
  if not settings.memory_enabled then return false end
  local info = opts.memory or M.memory_info()
  if not info then return false end
  local was_notified = state.memory_notified == true
  local old_since = state.memory_high_since
  local old_at = state.memory_notified_at
  local notify, next_notified, next_since = M.sustained_decision(
    info.used_percent, settings.memory_threshold, was_notified,
    old_since, now, 60, 5)
  local repeat_due = was_notified and next_notified and
    info.used_percent >= settings.memory_threshold and
    (not old_at or now - old_at >= M.REPEAT_SECONDS.memory)
  state.memory_notified = next_notified
  state.memory_high_since = next_since
  if not next_notified then state.memory_notified_at = nil end
  if not notify and not repeat_due then return false end
  local body = string.format("%d%% used · %s of %s",
    math.floor(info.used_percent + 0.5),
    format_kb(info.used_kb), format_kb(info.total_kb))
  if info.swap_total_kb > 0 and info.swap_used_percent >= 1 then
    body = body .. string.format(" · swap %d%%",
      math.floor(info.swap_used_percent + 0.5))
  end
  local send = opts.send or M.send
  local ok = send("High memory usage", body, {
    app_name = "Signal", icon = "utilities-system-monitor",
    urgency = "normal",
  })
  if not ok then
    state.memory_notified = was_notified
    state.memory_high_since = old_since
    state.memory_notified_at = old_at
    return false
  end
  state.memory_notified_at = now
  return true
end

local THERMAL_NAMES = {
  coretemp = true, k10temp = true, zenpower = true,
  cpu_thermal = true, soc_thermal = true, x86_pkg_temp = true,
}

local function read_trimmed(path)
  local text = U.read(path)
  if not text then return nil end
  text = U.trim(text)
  return text ~= "" and text or nil
end

local function dir_names(path)
  local names = {}
  local p = io.popen("ls -1 " .. U.shell_quote(path) .. " 2>/dev/null")
  if not p then return names end
  for line in p:lines() do
    line = U.trim(line)
    if line ~= "" then names[#names + 1] = line end
  end
  p:close()
  table.sort(names)
  return names
end

function M.thermal_sensors()
  local root = os.getenv("SIGNAL_THERMAL_ROOT")
  if not root or root == "" then root = "/sys/class" end
  local found, fallback = {}, {}
  local hwmon_root = root .. "/hwmon"
  for _, dir in ipairs(dir_names(hwmon_root)) do
    local base = hwmon_root .. "/" .. dir
    local chip = read_trimmed(base .. "/name") or ""
    local key = chip:lower()
    local is_cpu = THERMAL_NAMES[key] == true
    if is_cpu then
      local p = io.popen("ls -1 " .. U.shell_quote(base) .. "/temp*_input 2>/dev/null")
      if p then
        local files = {}
        for line in p:lines() do
          line = U.trim(line)
          if line ~= "" then files[#files + 1] = line end
        end
        p:close()
        table.sort(files)
        for _, file in ipairs(files) do
          local raw = tonumber(read_trimmed(file) or "")
          if raw then
            local label_file = file:gsub("_input$", "_label")
            local label = read_trimmed(label_file)
            local name = chip
            if label and label ~= "" then name = chip .. " " .. label end
            found[#found + 1] = { name = name, temp_c = raw / 1000 }
          end
        end
      end
    end
  end
  local zone_root = root .. "/thermal"
  for _, dir in ipairs(dir_names(zone_root)) do
    if dir:match("^thermal_zone%d+$") then
      local base = zone_root .. "/" .. dir
      local kind = read_trimmed(base .. "/type") or ""
      local key = kind:lower()
      local raw = tonumber(read_trimmed(base .. "/temp") or "")
      if raw then
        local entry = { name = kind ~= "" and kind or dir, temp_c = raw / 1000 }
        if THERMAL_NAMES[key] or key:find("cpu", 1, true) or
           key:find("soc", 1, true) then
          found[#found + 1] = entry
        elseif key == "acpitz" then
          fallback[#fallback + 1] = entry
        end
      end
    end
  end
  if #found == 0 then found = fallback end
  return found
end

function M.check_thermal(now, settings, state, opts)
  opts = opts or {}
  if not settings.thermal_enabled then return false end
  local sensors = opts.sensors
  if sensors == nil then sensors = M.thermal_sensors() end
  if #sensors == 0 then return false end
  local hottest = sensors[1]
  for i = 2, #sensors do
    if sensors[i].temp_c > hottest.temp_c then hottest = sensors[i] end
  end
  local was_notified = state.thermal_notified == true
  local old_since = state.thermal_high_since
  local old_at = state.thermal_notified_at
  local notify, next_notified, next_since = M.sustained_decision(
    hottest.temp_c, settings.thermal_threshold, was_notified,
    old_since, now, 30, 5)
  local repeat_due = was_notified and next_notified and
    hottest.temp_c >= settings.thermal_threshold and
    (not old_at or now - old_at >= M.REPEAT_SECONDS.thermal)
  state.thermal_notified = next_notified
  state.thermal_high_since = next_since
  if not next_notified then state.thermal_notified_at = nil end
  if not notify and not repeat_due then return false end
  local body = string.format("%.0f°C on %s",
    hottest.temp_c, tostring(hottest.name or "CPU"))
  local send = opts.send or M.send
  local ok = send("High CPU temperature", body, {
    app_name = "Signal", icon = "temperature-high", urgency = "normal",
  })
  if not ok then
    state.thermal_notified = was_notified
    state.thermal_high_since = old_since
    state.thermal_notified_at = old_at
    return false
  end
  state.thermal_notified_at = now
  return true
end

function M.check_updates(now, settings, state, opts)
  opts = opts or {}
  if not settings.updates_enabled then return false end
  local update_state = opts.update_state
  if update_state == nil then
    local ok, value = pcall(function()
      return require("signal.update").reconcile_state()
    end)
    update_state = ok and value or nil
  end
  if not update_state or update_state.available ~= true then
    state.update_notified_head = nil
    state.update_notified_session = nil
    return false
  end
  local head = tostring(update_state.remote_head or update_state.target or
    update_state.checked_at or update_state.message or "available")
  local session = opts.session or M.session_key()
  if state.update_notified_head == head and
     state.update_notified_session == session then
    return false
  end
  local message = tostring(update_state.message or "Update available")
  local body = message .. " · Open Settings → About to update"
  local send = opts.send or M.send
  local ok = send("Signal update available", body, {
    app_name = "Signal", icon = "software-update-available",
    urgency = "normal",
  })
  if ok then
    state.update_notified_head = head
    state.update_notified_session = session
    return true
  end
  return false
end

function M.check_reboot(now, settings, state, opts)
  opts = opts or {}
  if not settings.reboot_enabled then return false end
  local path = opts.reboot_required_path or os.getenv("SIGNAL_REBOOT_REQUIRED")
  if not path or path == "" then path = "/run/reboot-required" end
  if not U.exists(path) then
    state.reboot_notified = false
    state.reboot_notified_session = nil
    return false
  end
  local session = opts.session or M.session_key()
  if state.reboot_notified and state.reboot_notified_session == session then
    return false
  end
  local body = "Restart to finish system updates"
  local pkgs = U.read("/run/reboot-required.pkgs")
  if pkgs and pkgs ~= "" then
    local names = {}
    for line in pkgs:gmatch("[^\r\n]+") do
      local name = U.trim(line)
      if name ~= "" then names[#names + 1] = name end
      if #names >= 3 then break end
    end
    if #names > 0 then body = body .. " · " .. table.concat(names, ", ") end
  end
  local send = opts.send or M.send
  local ok = send("Restart required", body, {
    app_name = "Signal", icon = "system-reboot", urgency = "normal",
  })
  if ok then
    state.reboot_notified = true
    state.reboot_notified_session = session
    return true
  end
  return false
end

function M.check_build(now, settings, state, opts)
  opts = opts or {}
  if not settings.build_enabled then return false end
  local info = opts.build_info
  if info == nil then
    local ok, value = pcall(function()
      return require("signal.build_info").status()
    end)
    info = ok and value or nil
  end
  if not info or not info.stale then
    state.build_notified_session = nil
    return false
  end
  local session = opts.session or M.session_key()
  if state.build_notified_session == session then return false end
  local reasons = info.reasons or {}
  if #reasons == 0 then
    reasons = { "installed build is out of date" }
  end
  local body = table.concat(reasons, " · ") ..
    " · Run Update Signal or ./signal update"
  local send = opts.send or M.send
  local ok = send("Reinstall required", body, {
    app_name = "Signal", icon = "system-software-install",
    urgency = "normal",
  })
  if ok then
    state.build_notified_session = session
    return true
  end
  return false
end

function M.tick(now, opts)
  opts = opts or {}
  now = now or os.time()
  local state = opts.state or M.load_state()
  if not opts.ignore_dnd and M.dnd_enabled() then
    return 0, false, 0, false, false, false, false, false, state
  end
  local raw = opts.raw or require("signal.theme").load_raw()
  local settings = M.settings(raw)
  local sent = M.check_calendar(now, settings, state, {
    events = opts.events, raw = raw, send = opts.send,
  })
  local battery = M.check_battery(now, settings, state, {
    summary = opts.summary, batteries = opts.batteries, send = opts.send,
  })
  local fs_sent = M.check_filesystem(now, settings, state, {
    filesystems = opts.filesystems, send = opts.send,
  })
  local mem_sent = M.check_memory(now, settings, state, {
    memory = opts.memory, send = opts.send,
  })
  local thermal_sent = M.check_thermal(now, settings, state, {
    sensors = opts.sensors, send = opts.send,
  })
  local update_sent = M.check_updates(now, settings, state, {
    update_state = opts.update_state, send = opts.send,
    session = opts.session,
  })
  local reboot_sent = M.check_reboot(now, settings, state, {
    reboot_required_path = opts.reboot_required_path, send = opts.send,
    session = opts.session,
  })
  local build_sent = M.check_build(now, settings, state, {
    build_info = opts.build_info, send = opts.send,
    session = opts.session,
  })
  if not opts.state then M.save_state(state) end
  return sent, battery, fs_sent, mem_sent, thermal_sent, update_sent,
    reboot_sent, build_sent, state
end

local function has_calendar_config()
  local Cal = require("signal.calendar")
  if #Cal.load_accounts() > 0 then return true end
  if U.exists(Cal.LOCAL_ICS) then return true end
  if U.exists(S.CONFIG_HOME .. "/goa-1.0/accounts.conf") then return true end
  if U.exists(Cal.EDS_CACHE) then return true end
  return false
end

local function calendar_sync_running()
  local p = io.popen("pgrep -f '[s]ignal-de-calendar --sync' 2>/dev/null")
  local running = p and p:read("*l")
  if p then p:close() end
  return running ~= nil and running ~= ""
end

local function spawn_calendar_sync()
  if calendar_sync_running() then return false end
  local bin = S.ROOT .. "/bin/signal-de-calendar"
  if not U.exists(bin) then return false end
  U.spawn_detached(U.shell_quote(bin) .. " --sync")
  return true
end

function M.run_daemon(opts)
  opts = opts or {}
  U.mkdir(S.CACHE .. "/ui")
  local existing = existing_daemon()
  if existing then
    local old_sock = (U.read("/proc/" .. tostring(existing) .. "/environ") or "")
      :match("NIRI_SOCKET=([^%z]*)") or ""
    local my_sock = session_socket() or ""
    if my_sock ~= "" and old_sock ~= "" and old_sock ~= my_sock then
      os.execute("kill " .. tostring(existing) .. " >/dev/null 2>&1")
      for _ = 1, 25 do
        if not pid_alive(existing) then break end
        os.execute("sleep 0.05")
      end
      if pid_alive(existing) then
        os.execute("kill -9 " .. tostring(existing) .. " >/dev/null 2>&1")
      end
    else
      return
    end
  end
  U.write(M.PID_FILE, tostring(own_pid()) .. "\n")
  local sock = session_socket()
  local interval = tonumber(opts.interval) or 15
  local last_sync_attempt = 0
  local first_sync = true
  local last_saved_state = ""
  while session_alive(sock) do
    local now = os.time()
    local ok, err = pcall(function()
      local raw = require("signal.theme").load_raw()
      local settings = M.settings(raw)
      if settings.calendar_enabled and has_calendar_config() and
         (first_sync or now - last_sync_attempt >= 600) then
        first_sync = false
        last_sync_attempt = now
        spawn_calendar_sync()
      end
      if settings.updates_enabled or settings.build_enabled then
        pcall(function() require("signal.update").maybe_background_check(nil) end)
      end
      local state = M.load_state()
      M.tick(now, { raw = raw, state = state })
      local encoded = JSON.encode(state)
      if encoded ~= last_saved_state then
        M.save_state(state)
        last_saved_state = encoded
      end
    end)
    if not ok then log_line("check failed: " .. tostring(err)) end
    for _ = 1, interval do
      if not session_alive(sock) then break end
      os.execute("sleep 1")
    end
  end
  local pid = tonumber((U.read(M.PID_FILE) or ""):match("^%s*(%d+)"))
  if pid and pid == own_pid() then os.remove(M.PID_FILE) end
end

return M
