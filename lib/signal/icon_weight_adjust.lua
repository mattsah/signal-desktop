-- Adaptive line-weight tuning for SVG icons. Renders each icon through
-- GdkPixbuf/librsvg, measures average stroke thickness (2 * area / perimeter),
-- and tunes it toward the Firefox reference weight.
--   * Stroke-based icons have missing/default stroke widths made explicit and
--     all widths scaled uniformly until the rendered weight matches.
--   * Filled/path-based icons add a matching stroke to thin fill paths, or use
--     a small erosion filter for overly bold solid shapes.
-- Run with Lua 5.3 + lua-lgi:
--   lua5.3 lib/signal/icon_weight_adjust.lua <theme-dir> [...]
local lgi = require("lgi")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")

local TARGET = 2.17
local THRESHOLD = 96

local function read(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function write(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
end

local function root_scale(text)
  local root = text:match("<svg[^>]*>") or ""
  local vb = root:match('viewBox%s*=%s*"([^"]*)"') or
    root:match("viewBox%s*=%s*'([^']*)'")
  local vbmax
  if vb then
    local _, _, w, h = vb:match(
      "^%s*([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)")
    w, h = tonumber(w), tonumber(h)
    if w or h then vbmax = math.max(w or 0, h or 0) end
  else
    local w = tonumber(root:match('width%s*=%s*"([%d%.]+)') or "")
    local h = tonumber(root:match('height%s*=%s*"([%d%.]+)') or "")
    if w or h then vbmax = math.max(w or 0, h or 0) end
  end
  if not vbmax or vbmax <= 0 then vbmax = 48 end
  return vbmax / 48
end

local function remove_filter(text)
  if not text:find('filter="url(#signal-edge)"', 1, true) then return text end
  text = text:gsub('<defs><filter id="signal%-edge".-</filter></defs>', "", 1)
  text = text:gsub('<g filter="url%(#signal%-edge%)">', "", 1)
  local close = text:find("</svg>", 1, true)
  if close then
    local before = text:sub(1, close - 1)
    local start, finish = before:find("</g>%s*$")
    if start then
      text = before:sub(1, start - 1) .. before:sub(finish + 1) .. text:sub(close)
    end
  end
  return text
end

local function with_filter(text, operator, radius_px)
  local bare = remove_filter(text)
  local radius = radius_px * root_scale(bare)
  local defs = string.format(
    '<defs><filter id="signal-edge" x="-10%%" y="-10%%" width="120%%" height="120%%" color-interpolation-filters="sRGB"><feMorphology operator="%s" radius="%.3f"/></filter></defs><g filter="url(#signal-edge)">',
    operator, radius)
  local s = bare:find("<svg", 1, true)
  if not s then return bare end
  local gt = bare:find(">", s, true)
  if not gt then return bare end
  local close = bare:find("</svg>", gt + 1, true)
  if not close then return bare end
  return bare:sub(1, gt) .. defs .. bare:sub(gt + 1, close - 1) ..
    "</g>" .. bare:sub(close)
end

local function metric(path)
  local ok, pb = pcall(GdkPixbuf.Pixbuf.new_from_file_at_size, path, 48, 48)
  if not ok or not pb then return nil end
  local w, h = pb:get_width(), pb:get_height()
  local nch = pb:get_n_channels()
  local rs = pb:get_rowstride()
  local data = pb:get_pixels() or ""
  local function opaque(x, y)
    if x < 0 or y < 0 or x >= w or y >= h then return false end
    local idx = y * rs + x * nch + 3
    local a = data:byte(idx + 1)
    return a and a >= THRESHOLD
  end
  local area, perim = 0, 0
  for y = 0, h - 1 do
    for x = 0, w - 1 do
      if opaque(x, y) then
        area = area + 1
        if not opaque(x - 1, y) then perim = perim + 1 end
        if not opaque(x + 1, y) then perim = perim + 1 end
        if not opaque(x, y - 1) then perim = perim + 1 end
        if not opaque(x, y + 1) then perim = perim + 1 end
      end
    end
  end
  if perim == 0 then return 0 end
  return 2 * area / perim
end

local function metric_svg(text, tmp_path)
  write(tmp_path, text)
  local m = metric(tmp_path)
  os.remove(tmp_path)
  return m
end

local function has_visible_stroke(text)
  for v in text:gmatch('stroke%s*=%s*"([^"]*)"') do
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  for v in text:gmatch("stroke%s*=%s*'([^']*)'") do
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  for v in text:gmatch("stroke%s*:%s*([^;\"']+)") do
    v = v:match("^%s*(.-)%s*$")
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  return false
end

local function has_outline_stroke(text)
  if not has_visible_stroke(text) then return false end
  return text:find('fill="none"', 1, true) ~= nil or
    text:find("fill:none", 1, true) ~= nil or
    text:find("fill: none", 1, true) ~= nil
end

local function tag_has_visible_stroke(tag)
  for v in tag:gmatch('stroke%s*=%s*"([^"]*)"') do
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  for v in tag:gmatch("stroke%s*=%s*'([^']*)'") do
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  for v in tag:gmatch("stroke%s*:%s*([^;\"']+)") do
    v = v:match("^%s*(.-)%s*$")
    if v ~= "" and v ~= "none" and v ~= "transparent" then return true end
  end
  return false
end

-- Make implicit default stroke widths explicit so they can be scaled with the
-- rest of the icon. A visible stroke without stroke-width renders at 1 user
-- unit; adding stroke-width="1" preserves rendering exactly.
local function explicit_stroke_defaults(text)
  return (text:gsub("<%a[^>]->", function(tag)
    if not tag_has_visible_stroke(tag) then return tag end
    if tag:find("stroke%-width", 1, false) then return tag end
    local closing = tag:match("/%s*>$") and "/>" or ">"
    local inner = tag:sub(1, #tag - #closing)
    return inner .. ' stroke-width="1"' .. closing
  end))
end

local function format_num(n, min_value, max_value)
  if min_value and n < min_value then n = min_value end
  if max_value and n > max_value then n = max_value end
  local out = string.format("%.3f", n):gsub("0+$", ""):gsub("%.$", "")
  if out == "" then out = "0" end
  return out
end

local function scale_stroke_widths(text, factor)
  text = text:gsub('(stroke%-width%s*=%s*")([%d%.]+)(%a*)(")',
    function(pre, n, unit, post)
      return pre .. format_num(tonumber(n) * factor, 0.05, 10000) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*=%s*')([%d%.]+)(%a*)(')",
    function(pre, n, unit, post)
      return pre .. format_num(tonumber(n) * factor, 0.05, 10000) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*:%s*)([%d%.]+)(%a*)",
    function(pre, n, unit)
      return pre .. format_num(tonumber(n) * factor, 0.05, 10000) .. unit
    end)
  return text
end

local function tune_stroke_icon(text, tmp_path)
  local bare = remove_filter(text)
  local m = metric_svg(bare, tmp_path)
  if not m then return nil end
  if m >= TARGET - 0.06 then return nil end
  local base = explicit_stroke_defaults(bare)
  local factor = math.max(0.5, math.min(6, TARGET / math.max(m, 0.1)))
  local best_text, best_m = base, m
  for _ = 1, 6 do
    local candidate = scale_stroke_widths(base, factor)
    local cm = metric_svg(candidate, tmp_path)
    if not cm then break end
    if math.abs(cm - TARGET) < math.abs(best_m - TARGET) then
      best_text, best_m = candidate, cm
    end
    if math.abs(cm - TARGET) <= 0.06 then break end
    local adjust = math.max(0.6, math.min(1.6, TARGET / math.max(cm, 0.1)))
    factor = math.max(0.1, math.min(8, factor * adjust))
  end
  if best_text == bare or best_text == text then return nil end
  if math.abs(best_m - TARGET) > 0.42 and best_m <= m then return nil end
  return best_text
end

local function add_stroke(text, sw_px)
  if sw_px <= 0 then return text end
  local scale = root_scale(text)
  local width = format_num(sw_px * scale, 0.01, 100000)
  return (text:gsub("<%a[^>]->", function(tag)
    local fill = tag:match('fill="([^"]+)"') or tag:match("fill='([^']+)'")
    if not fill or fill == "none" or fill:match("^url%(") then return tag end
    local stroke = tag:match('stroke="([^"]*)"') or
      tag:match("stroke='([^']*)'")
    if stroke and stroke ~= "none" and stroke ~= fill then return tag end
    tag = tag:gsub('%s+stroke%-width%s*=%s*"[^"]*"', "")
    tag = tag:gsub("%s+stroke%-width%s*=%s*'[^']*'", "")
    if tag:find('stroke="', 1, true) then
      tag = tag:gsub('stroke="[^"]*"', 'stroke="' .. fill .. '"', 1)
    elseif tag:find("stroke='", 1, true) then
      tag = tag:gsub("stroke='[^']*'", "stroke='" .. fill .. "'", 1)
    else
      local closing = tag:match("/%s*>$") and "/>" or ">"
      tag = tag:sub(1, #tag - #closing) .. ' stroke="' .. fill .. '"' ..
        closing
    end
    local closing = tag:match("/%s*>$") and "/>" or ">"
    return tag:sub(1, #tag - #closing) .. ' stroke-width="' .. width .. '"' ..
      closing
  end))
end

local function build_variant(bare, sw, filtered)
  local text = add_stroke(bare, sw)
  if filtered then
    text = with_filter(text, "erode", 0.10)
  end
  return text
end

local function tune_fill_stroke(bare, filtered, tmp_path)
  local m0 = metric_svg(build_variant(bare, 0, filtered), tmp_path)
  if not m0 then return 0, nil end
  if math.abs(m0 - TARGET) <= 0.06 or m0 >= TARGET then return 0, m0 end
  -- Morphology and stroke width responses are nonlinear near fine gaps, so
  -- scan for the closest rendered weight instead of assuming a local slope.
  local best_sw, best_m = 0, m0
  local best_score = math.abs(m0 - TARGET)
  local function probe(sw)
    local m = metric_svg(build_variant(bare, sw, filtered), tmp_path)
    if not m then return end
    local score = math.abs(m - TARGET)
    if score < best_score then
      best_sw, best_m, best_score = sw, m, score
    end
  end
  for sw = 0.1, 3.0, 0.1 do
    probe(sw)
    if best_score <= 0.05 then break end
  end
  local center = best_sw
  if center > 0 and best_score > 0.05 then
    for step = -5, 5 do
      local sw = center + step * 0.02
      if sw > 0 then probe(sw) end
    end
  end
  if best_score >= math.abs(m0 - TARGET) then return 0, m0 end
  return best_sw, best_m
end

local function adjust_file(path, tmp_path)
  local text = read(path)
  if not text then return false end
  local outline_stroke = has_outline_stroke(text)
  if path:find("/apps/", 1, true) and outline_stroke then
    local tuned = tune_stroke_icon(text, tmp_path)
    if tuned then
      write(path, tuned)
      return true
    end
  end
  local has_fill = text:find('fill="#', 1, true) ~= nil or
    text:find("fill='#", 1, true) ~= nil
  if not text:find('filter="url(#signal-edge)"', 1, true) and
     (outline_stroke or not has_fill) then
    return false
  end
  local bare = remove_filter(text)
  local m_bare = metric_svg(bare, tmp_path)
  if not m_bare then return false end
  local filtered = with_filter(bare, "erode", 0.10)
  local m_filtered = metric_svg(filtered, tmp_path)
  if not m_filtered then return false end

  local bare_score = math.abs(m_bare - TARGET)
  local filtered_score = math.abs(m_filtered - TARGET)
  local new_text
  if bare_score <= filtered_score then
    if bare_score <= 0.06 then
      new_text = bare
    else
      local sw = tune_fill_stroke(bare, false, tmp_path)
      new_text = build_variant(bare, sw, false)
    end
  else
    if filtered_score <= 0.06 then
      new_text = filtered
    else
      local sw = tune_fill_stroke(bare, true, tmp_path)
      new_text = build_variant(bare, sw, true)
    end
  end
  if new_text == text then return false end
  write(path, new_text)
  return true
end

local changed, total = 0, 0
local tmp_path = os.tmpname()
for i = 1, #arg do
  local dir = arg[i]
  local p = io.popen("find '" .. tostring(dir):gsub("'", "'\\''") ..
    "' -type f -name '*.svg' -print0 2>/dev/null")
  local files = {}
  if p then
    local data = p:read("*a") or ""
    p:close()
    local pos = 1
    while pos <= #data do
      local z = data:find("\0", pos, true)
      local path
      if z then path = data:sub(pos, z - 1); pos = z + 1
      else path = data:sub(pos); pos = #data + 1 end
      if path ~= "" then files[#files + 1] = path end
    end
  end
  table.sort(files)
  for _, path in ipairs(files) do
    local text = read(path)
    if text and (text:find('filter="url(#signal-edge)"', 1, true) or
        (text:find('fill="#', 1, true) and text:find('stroke="none"', 1, true)) or
        has_visible_stroke(text)) then
      total = total + 1
      if adjust_file(path, tmp_path) then changed = changed + 1 end
    end
  end
end
os.remove(tmp_path)
io.write(string.format("icon weights adjusted: %d/%d\n", changed, total))
