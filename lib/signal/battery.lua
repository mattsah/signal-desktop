-- Battery status from /sys/class/power_supply (for Waybar + battery dropdown).
local U = require("signal.util")

local M = {}

function M.root()
  local override = os.getenv("SIGNAL_BATTERY_ROOT")
  if override and override ~= "" then return override end
  return "/sys/class/power_supply"
end

local function read_text(path)
  local value = U.read(path)
  if not value then return nil end
  value = U.trim(value)
  if value == "" then return nil end
  return value
end

local function read_num(path)
  return tonumber(read_text(path) or "")
end

local function list_dirs(root)
  local names = {}
  local p = io.popen("ls -1 " .. U.shell_quote(root) .. " 2>/dev/null")
  if not p then return names end
  for line in p:lines() do
    line = U.trim(line)
    if line ~= "" then names[#names + 1] = line end
  end
  p:close()
  table.sort(names)
  return names
end

local function read_battery(root, name)
  local dir = root .. "/" .. name
  local kind = read_text(dir .. "/type") or ""
  if kind ~= "Battery" and not name:match("^BAT") then return nil end

  local energy_now = read_num(dir .. "/energy_now")
  local energy_full = read_num(dir .. "/energy_full")
  local charge_now = read_num(dir .. "/charge_now")
  local charge_full = read_num(dir .. "/charge_full")
  local energy_full_design = read_num(dir .. "/energy_full_design")
  local charge_full_design = read_num(dir .. "/charge_full_design")
  local current_now = read_num(dir .. "/current_now")
  local voltage_now = read_num(dir .. "/voltage_now")
  local power_now = read_num(dir .. "/power_now")
  if not power_now and current_now and voltage_now and
     current_now > 0 and voltage_now > 0 then
    -- current_now is uA and voltage_now is uV; result in uW.
    power_now = current_now * voltage_now / 1000000
  end

  local capacity = read_num(dir .. "/capacity")
  if not capacity then
    if energy_now and energy_full and energy_full > 0 then
      capacity = energy_now / energy_full * 100
    elseif charge_now and charge_full and charge_full > 0 then
      capacity = charge_now / charge_full * 100
    else
      capacity = 0
    end
  end
  capacity = math.max(0, math.min(100, math.floor(capacity + 0.5)))

  -- Battery health: current full capacity as a percentage of design capacity,
  -- so a worn battery reports below 100% even while "full".
  local health = nil
  if energy_full and energy_full_design and energy_full_design > 0 then
    health = energy_full / energy_full_design * 100
  elseif charge_full and charge_full_design and charge_full_design > 0 then
    health = charge_full / charge_full_design * 100
  end
  if health then health = math.max(0, math.min(100, math.floor(health + 0.5))) end

  local status = read_text(dir .. "/status") or "Unknown"
  local lower = status:lower()
  local charging = lower == "charging"
  local discharging = lower == "discharging"
  local full = lower == "full"
  local not_charging = lower == "not charging"

  local eta_seconds, eta_kind = nil, nil
  if charging then
    eta_kind = "full"
    if energy_now and energy_full and energy_full > energy_now and
       power_now and power_now > 0 then
      eta_seconds = (energy_full - energy_now) / power_now * 3600
    elseif charge_now and charge_full and charge_full > charge_now and
       current_now and current_now > 0 then
      eta_seconds = (charge_full - charge_now) / current_now * 3600
    end
  elseif discharging then
    eta_kind = "empty"
    if energy_now and power_now and power_now > 0 then
      eta_seconds = energy_now / power_now * 3600
    elseif charge_now and current_now and current_now > 0 then
      eta_seconds = charge_now / current_now * 3600
    end
  end

  local model = read_text(dir .. "/model_name")
  local manufacturer = read_text(dir .. "/manufacturer")
  local display_name = model
  if not display_name or display_name == "" then display_name = name end

  return {
    name = name,
    model_name = model or "",
    manufacturer = manufacturer or "",
    display_name = display_name,
    capacity = capacity,
    status = status,
    charging = charging,
    discharging = discharging,
    full = full,
    not_charging = not_charging,
    charged = full or not_charging,
    health = health,
    plugged = charging or full or not_charging,
    energy_now = energy_now,
    energy_full = energy_full,
    charge_now = charge_now,
    charge_full = charge_full,
    power_now = power_now,
    eta_seconds = eta_seconds,
    eta_kind = eta_kind,
  }
end

function M.batteries(root)
  root = root or M.root()
  local list = {}
  for _, name in ipairs(list_dirs(root)) do
    local battery = read_battery(root, name)
    if battery then list[#list + 1] = battery end
  end
  return list
end

function M.available(root)
  return #M.batteries(root) > 0
end

function M.summary(list)
  list = list or {}
  if #list == 0 then return nil end
  if #list == 1 then
    local b = list[1]
    return {
      capacity = b.capacity,
      status = b.status,
      charging = b.charging,
      discharging = b.discharging,
      full = b.full,
      not_charging = b.not_charging,
      charged = b.charged,
      health = b.health,
      plugged = b.plugged,
      eta_seconds = b.eta_seconds,
      eta_kind = b.eta_kind,
      batteries = list,
    }
  end

  local all_energy, all_charge = true, true
  for _, b in ipairs(list) do
    if not b.energy_full then all_energy = false end
    if not b.charge_full then all_charge = false end
  end
  local total_weight, weighted_capacity = 0, 0
  local any_charging, any_discharging, all_full = false, false, true
  local all_charged = true
  local eta_sum, eta_count = 0, 0
  for _, b in ipairs(list) do
    local weight = all_energy and b.energy_full or
      (all_charge and b.charge_full) or 1
    total_weight = total_weight + weight
    weighted_capacity = weighted_capacity + b.capacity * weight
    if b.charging then any_charging = true end
    if b.discharging then any_discharging = true end
    if not b.full and not b.charging then all_full = false end
    if not b.charged then all_charged = false end
    if b.eta_seconds then
      eta_sum = eta_sum + b.eta_seconds
      eta_count = eta_count + 1
    end
  end
  local capacity = total_weight > 0 and
    math.floor(weighted_capacity / total_weight + 0.5) or 0
  local status = "Unknown"
  if any_charging then
    status = "Charging"
  elseif any_discharging then
    status = "Discharging"
  elseif all_full then
    status = "Full"
  else
    status = list[1].status or "Unknown"
  end
  local eta_seconds = eta_count > 0 and (eta_sum / eta_count) or nil
  local eta_kind = any_charging and "full" or
    (any_discharging and "empty" or nil)
  return {
    capacity = capacity,
    status = status,
    charging = any_charging,
    discharging = any_discharging,
    full = all_full,
    charged = all_charged,
    health = list[1].health,
    plugged = any_charging or all_full or
      (list[1].plugged == true),
    eta_seconds = eta_seconds,
    eta_kind = eta_kind,
    batteries = list,
  }
end

function M.format_duration(seconds)
  if not seconds then return nil end
  local minutes = math.max(1, math.floor(seconds / 60 + 0.5))
  if minutes < 60 then return tostring(minutes) .. " min" end
  local hours = math.floor(minutes / 60)
  local mins = minutes % 60
  if mins == 0 then return tostring(hours) .. " h" end
  return tostring(hours) .. " h " .. tostring(mins) .. " min"
end

function M.status_text(status)
  local lower = tostring(status or ""):lower()
  if lower == "charging" then return "Charging" end
  if lower == "discharging" then return "Discharging" end
  if lower == "full" then return "Full" end
  if lower == "not charging" then return "Not charging" end
  if lower == "unknown" then return "Unknown" end
  return tostring(status or "Unknown")
end

return M
