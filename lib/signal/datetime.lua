-- Shared Date & Time display preferences (~/.config/signal-de/theme.conf keys).
-- Pure Lua; callers pass a raw theme table from T.load_raw().
local M = {}

local function normalized(raw)
  raw = raw or {}
  return {
    time_format = raw.time_format == "12h" and "12h" or "24h",
    date_format = raw.date_format == "day_month" and "day_month" or "month_day",
    week_start = raw.week_start == "sunday" and "sunday" or "monday",
  }
end

function M.config(raw)
  return normalized(raw)
end

function M.time_pattern(raw)
  return normalized(raw).time_format == "12h" and "%I:%M %p" or "%H:%M"
end

function M.date_short(raw)
  return normalized(raw).date_format == "day_month" and "%a %d %b" or "%a %b %d"
end

function M.date_long(raw)
  return normalized(raw).date_format == "day_month" and "%A, %d %B" or "%A, %B %d"
end

function M.date_tooltip(raw)
  return normalized(raw).date_format == "day_month" and "%A, %d %B %Y"
    or "%A, %B %d, %Y"
end

function M.format_time(raw, epoch)
  return os.date(M.time_pattern(raw), epoch)
end

function M.format_date_short(raw, epoch)
  return os.date(M.date_short(raw), epoch)
end

function M.format_date_long(raw, epoch)
  return os.date(M.date_long(raw), epoch)
end

function M.weekday_labels(raw)
  local base = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
  if normalized(raw).week_start == "sunday" then
    return { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
  end
  return base
end

-- Column index (0-6) for an os.date("*t").wday value (1=Sunday..7=Saturday).
function M.first_day_offset(wday, week_start)
  if week_start == "sunday" then
    return (wday - 1) % 7
  end
  return (wday + 5) % 7
end

return M
