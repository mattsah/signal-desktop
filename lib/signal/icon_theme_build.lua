-- Build Signal's custom icon theme from Candy without Python: grade every
-- Candy SVG into a muted, dark, synthwave/retrowave low-fi palette, sharpen
-- line work (thinner strokes, flat caps, miter joins, squarer corners), and
-- replace the folder family with squarer, less cartoonish custom folders.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.VERSION = "42"
M.NAMES = {
  dark = "Signal-Candy-Dark",
  light = "Signal-Candy-Light",
}
-- Fixed monochrome tray themes: light glyphs on dark mode, dark glyphs on
-- light mode. They are generated once per bundle, never per wallpaper palette.
M.TRAY_NAMES = {
  dark = "Signal-Tray-Dark",
  light = "Signal-Tray-Light",
}
M.TRAY_COLORS = {
  dark = "#e8e4e3",
  light = "#161210",
}
M.TRAY_STROKE_SCALE = 1.15

function M.version()
  return M.VERSION
end

function M.bundle_name()
  return "signal-icon-theme-" .. M.version() .. ".tar.gz"
end

function M.bundle_path()
  return S.ROOT .. "/assets/icon-themes/" .. M.bundle_name()
end

-- App icon names that Candy lacks, mapped to generic icons from our own set.
-- Desktop entries keep their app ids as Icon= names; these aliases keep icon
-- lookup inside the Signal theme instead of falling back to hicolor/Adwaita.
M.APP_ICON_ALIASES = {
  ["io.bassi.Amberol"] = "multimedia-audio-player",
  ["io.gitlab.ilshat_apps.manuscript"] = "accessories-text-editor",
  ["org.gnome.Showtime"] = "multimedia-video-player",
  ["com.flectar.mail"] = "internet-mail",
  ["signal-de-alacritty"] = "utilities-terminal",
}

-- Ordered semantic fallbacks for installed applications missing from Candy.
local SEMANTIC_RULES = {
  { categories = { "TerminalEmulator" },
    tokens = { "terminal", "console", "shell", "alacritty" },
    targets = { "utilities-terminal", "terminal" } },
  { categories = { "Email", "EmailClient" },
    tokens = { "mail", "email", "thunderbird", "geary", "flectar" },
    targets = { "internet-mail" } },
  { categories = { "TextEditor" },
    tokens = { "markdown", "manuscript", "editor", "notepad", "notes" },
    targets = { "accessories-text-editor" } },
  { categories = { "Music", "Audio" },
    tokens = { "music", "audio", "sound", "amberol", "rhythmbox", "spotify" },
    targets = { "multimedia-audio-player" } },
  { categories = { "Video", "AudioVideo", "Player" },
    tokens = { "video", "player", "showtime", "vlc", "celluloid" },
    targets = { "multimedia-video-player" } },
  { categories = { "Viewer", "Graphics" },
    tokens = { "image", "photo", "picture", "viewer", "loupe" },
    targets = { "multimedia-photo-viewer", "multimedia-photo-manager" } },
  { categories = { "Calendar" },
    tokens = { "calendar" },
    targets = { "office-calendar", "org.gnome.Calendar" } },
  { categories = { "ContactManagement", "Contacts" },
    tokens = { "contact", "address" },
    targets = { "org.gnome.Contacts" } },
  { categories = { "FileManager" },
    tokens = { "file-manager", "nautilus" },
    targets = { "system-file-manager" } },
  { categories = { "WebBrowser" },
    tokens = { "browser", "firefox", "chromium", "chrome" },
    targets = { "web-browser" } },
  { categories = { "Settings" },
    tokens = { "settings", "preferences" },
    targets = { "preferences-system", "applications-utilities" } },
  { categories = { "IDE" },
    tokens = { "code", "ide", "editor" },
    targets = { "accessories-text-editor", "applications-development" } },
  { categories = { "Development" },
    tokens = { "git", "develop" },
    targets = { "applications-development", "applications-utilities" } },
  { categories = { "Game" },
    targets = { "applications-games", "applications-utilities" } },
  { categories = { "Office" },
    targets = { "applications-office", "applications-utilities" } },
}

local function theme_icon_names(dest)
  local names = {}
  local p = io.popen("find " .. U.shell_quote(dest) ..
    " \\( -type f -o -type l \\) -printf '%f\\n' 2>/dev/null")
  if p then
    for line in p:lines() do
      local base = line:match("^(.+)%.svg$") or line:match("^(.+)%.png$")
        or line:match("^(.+)%.xpm$") or line
      if base ~= "" then names[base] = true end
    end
    p:close()
  end
  return names
end

function M.icon_names(dest)
  return theme_icon_names(dest)
end

function M.semantic_icon(entry, existing)
  local cats = entry.categories or {}
  local hay = ((entry.icon or "") .. " " .. (entry.id or "") .. " " ..
    (entry.name or "")):lower()
  for _, rule in ipairs(SEMANTIC_RULES) do
    local matched = false
    for _, category in ipairs(rule.categories or {}) do
      if cats[category] then matched = true; break end
    end
    if not matched then
      for _, token in ipairs(rule.tokens or {}) do
        if hay:find(token, 1, true) then matched = true; break end
      end
    end
    if matched then
      for _, target in ipairs(rule.targets or {}) do
        if existing[target] then return target end
      end
    end
  end
  for _, target in ipairs({ "applications-utilities", "application-x-executable" }) do
    if existing[target] then return target end
  end
  return nil
end

-- Create alias symlinks inside the theme's apps/scalable directory. Existing
-- app-specific icons in the theme are never replaced.
function M.apply_aliases(dest, extra, log)
  local aliases = {}
  for name, target in pairs(M.APP_ICON_ALIASES) do aliases[name] = target end
  for name, target in pairs(extra or {}) do aliases[name] = target end
  local existing = theme_icon_names(dest)
  local dir = dest .. "/apps/scalable"
  local added = 0
  for name, target in pairs(aliases) do
    if name ~= "" and not existing[name] and existing[target] then
      local link = dir .. "/" .. name .. ".svg"
      local ok = U.run("ln -sfn " .. U.shell_quote(target .. ".svg") .. " " ..
        U.shell_quote(link), { log = "/dev/null" })
      if ok then
        existing[name] = true
        added = added + 1
      end
    end
  end
  if added > 0 and log then
    log(string.format("added %d app icon alias%s", added, added == 1 and "" or "es"))
  end
  return added
end

local function clamp(v, lo, hi)
  if v < lo then return lo elseif v > hi then return hi end
  return v
end

local function hsl_to_rgb(h, s, l)
  h = (h % 360) / 360
  if s == 0 then
    local v = math.floor(clamp(l, 0, 1) * 255 + 0.5)
    return v, v, v
  end
  local function hue(p, q, t)
    if t < 0 then t = t + 1 end
    if t > 1 then t = t - 1 end
    if t < 1 / 6 then return p + (q - p) * 6 * t end
    if t < 1 / 2 then return q end
    if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
    return p
  end
  local q = l < 0.5 and l * (1 + s) or l + s - l * s
  local p = 2 * l - q
  local r = hue(p, q, h + 1 / 3)
  local g = hue(p, q, h)
  local b = hue(p, q, h - 1 / 3)
  return math.floor(clamp(r, 0, 1) * 255 + 0.5),
         math.floor(clamp(g, 0, 1) * 255 + 0.5),
         math.floor(clamp(b, 0, 1) * 255 + 0.5)
end

local function rgb_to_hsl(r, g, b)
  local maxv = math.max(r, g, b)
  local minv = math.min(r, g, b)
  local l = (maxv + minv) / 2
  local h, s = 0, 0
  if maxv ~= minv then
    local d = maxv - minv
    s = l > 0.5 and d / (2 - maxv - minv) or d / (maxv + minv)
    if maxv == r then
      h = (g - b) / d + (g < b and 6 or 0)
    elseif maxv == g then
      h = (b - r) / d + 2
    else
      h = (r - g) / d + 4
    end
    h = h * 60
  end
  return h % 360, s, l
end

local function hex_to_rgb(hex)
  if #hex == 3 then
    local r, g, b = hex:sub(1, 1), hex:sub(2, 2), hex:sub(3, 3)
    hex = r .. r .. g .. g .. b .. b
  end
  local n = tonumber(hex, 16)
  if not n then return 0, 0, 0 end
  return (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff
end

local function rgb_to_hex(r, g, b)
  return string.format("#%02x%02x%02x", r, g, b)
end

-- Synthwave neon accents: coral/red, orange, amber, mint/teal, cyan,
-- electric blue and indigo. Magenta/purple is folded toward blue/cyan or red
-- so the set does not become pink/purple heavy.
local HUE_ANCHORS = {
  { 0, 356 }, { 25, 18 }, { 55, 46 }, { 100, 175 }, { 150, 188 },
  { 195, 192 }, { 225, 205 }, { 260, 218 }, { 300, 200 },
  { 340, 188 }, { 342, 356 }, { 360, 356 },
}

local function synth_hue(h)
  h = h % 360
  for i = 1, #HUE_ANCHORS - 1 do
    local a, b = HUE_ANCHORS[i], HUE_ANCHORS[i + 1]
    if h >= a[1] and h <= b[1] then
      local t = (h - a[1]) / (b[1] - a[1])
      local d = b[2] - a[2]
      if d > 180 then d = d - 360 end
      if d < -180 then d = d + 360 end
      return (a[2] + d * t) % 360
    end
  end
  return h
end

M.TONES = {
  dark = { "#e0786f", "#6fb8c9", "#b9a35f" },
  light = { "#b95550", "#4f8e9e", "#97813f" },
}

local STYLES = {
  dark = {
    -- Neon synthwave accents with a narrow, flat lightness band; cool slate
    -- greys and slightly cool paper/ink keep neutral art consistent.
    sat = 0.36, gray_sat = 0.18,
    light_mul = 0.34, light_bias = 0.36, light_min = 0.40,
    light_max = 0.72,
    gray_mul = 0.34, gray_bias = 0.38, gray_min = 0.42, gray_max = 0.86,
    paper = { 208, 226, 228 },
    ink = { 44, 50, 58 },
    gray_tint = 205,
  },
  light = {
    sat = 0.30, gray_sat = 0.14,
    light_mul = 0.42, light_bias = 0.28, light_min = 0.30,
    light_max = 0.70,
    gray_mul = 0.40, gray_bias = 0.32, gray_min = 0.36, gray_max = 0.82,
    paper = { 230, 240, 240 },
    ink = { 28, 34, 42 },
    gray_tint = 205,
  },
}

local function grade_rgb(r, g, b, style)
  r, g, b = r / 255, g / 255, b / 255
  local h, s, l = rgb_to_hsl(r, g, b)
  -- Keep neutral highlights and ink readable while tinting mid greys.
  if s < 0.07 then
    if l > 0.93 then
      return style.paper[1], style.paper[2], style.paper[3]
    elseif l < 0.09 then
      return style.ink[1], style.ink[2], style.ink[3]
    end
    local nl = clamp(l * style.gray_mul + style.gray_bias,
      style.gray_min, style.gray_max)
    return hsl_to_rgb(style.gray_tint, style.gray_sat, nl)
  end
  local nh = synth_hue(h)
  local nl = clamp(l * style.light_mul + style.light_bias,
    style.light_min, style.light_max)
  -- Fade near-greys smoothly into the uniform target saturation.
  local t = clamp((s - 0.07) / 0.13, 0, 1)
  t = t * t * (3 - 2 * t)
  local ns = style.sat * t
  -- Cool hues read as more saturated than warm ones at equal HSL numbers.
  if nh >= 185 and nh <= 330 then ns = ns * 0.92 end
  return hsl_to_rgb(nh, ns, nl)
end

local function grade_hex(hex, style)
  local r, g, b = hex_to_rgb(hex)
  return rgb_to_hex(grade_rgb(r, g, b, style))
end

local function transform_svg(text, style)
  -- Grade hex colours first, then rgb() last, so newly generated hex output is
  -- never graded a second time (which previously made rgb()-based icons
  -- dimmer and less saturated than hex-based ones).
  -- #RRGGBB.
  text = text:gsub("#(%x%x%x%x%x%x)", function(hex)
    return grade_hex(hex, style)
  end)
  -- #RGB (not followed by another hex digit).
  text = text:gsub("#(%x%x%x)(%f[^%x])", function(hex, suffix)
    return grade_hex(hex, style) .. suffix
  end)
  -- rgb(r,g,b) used heavily by Candy gradients.
  text = text:gsub("rgb%(%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*%)",
    function(r, g, b)
      return grade_hex(rgb_to_hex(tonumber(r) or 0, tonumber(g) or 0,
        tonumber(b) or 0):sub(2), style)
    end)
  -- Keep icons flat: collapse each shading gradient to its average coloured
  -- stop so shapes read as flat neon fills instead of glossy gradients.
  local function flatten_gradient(block)
    local ss, ls, n = 0, 0, 0
    local best_h, best_score = nil, -1
    for hex in block:gmatch("#(%x%x%x%x%x%x)") do
      local r, g, b = hex_to_rgb(hex)
      local h, sat, l = rgb_to_hsl(r / 255, g / 255, b / 255)
      local score = sat * (0.35 + 0.65 * (1 - math.abs(l - 0.5) * 2))
      if score > best_score then
        best_score = score
        best_h = h
      end
      ss = ss + sat
      ls = ls + l
      n = n + 1
    end
    if n < 2 then return block end
    -- Reuse the strongest stop's hue rather than averaging hues (averaging
    -- warm and cool stops could invent purples we are deliberately avoiding).
    local flat = rgb_to_hex(hsl_to_rgb(best_h or 0, ss / n, ls / n)):sub(2)
    return (block:gsub("#(%x%x%x%x%x%x)", "#" .. flat))
  end
  text = text:gsub("(<linearGradient[^>]*>.-</linearGradient>)", flatten_gradient)
  text = text:gsub("(<radialGradient[^>]*>.-</radialGradient>)", flatten_gradient)
  return text
end

-- Restrict every icon to at most three flat palette tones and at least two
-- tones. All painted shapes get explicit flat fills/strokes; compound paths
-- are split into their component subpaths so distinct lines/shapes can use
-- different tones instead of a diagonal gradient across the whole icon.
local function normalize_tones(text, mode)
  local tones = M.TONES[mode] or M.TONES.dark
  local t1, t2, t3 = tones[1], tones[2], tones[3]

  local function trim(v)
    return (v:match("^%s*(.-)%s*$"))
  end

  local function get_style(tag)
    return tag:match('style%s*=%s*"([^"]*)"') or tag:match("style%s*=%s*'([^']*)'")
  end

  local function style_prop(style, prop)
    if not style then return nil end
    local v = style:match("^%s*" .. prop .. "%s*:%s*([^;]+)")
    if v then return trim(v) end
    v = style:match("[;%s]" .. prop .. "%s*:%s*([^;]+)")
    if v then return trim(v) end
    return nil
  end

  local function attr(tag, name)
    local v = tag:match('%s+' .. name .. '%s*=%s*"([^"]*)"')
    if v ~= nil then return v end
    v = tag:match("%s+" .. name .. "%s*=%s*'([^']*)'")
    return v
  end

  local function tag_paint(tag)
    local style = get_style(tag)
    return {
      fill_style = style_prop(style, "fill"),
      stroke_style = style_prop(style, "stroke"),
      fill = attr(tag, "fill"),
      stroke = attr(tag, "stroke"),
    }
  end

  local function clean_val(v)
    if not v then return nil end
    v = trim(v)
    if v == "" or v == "none" or v == "transparent" then return "none" end
    return v
  end

  local function strip_paint(tag)
    tag = tag:gsub('%s+fill%s*=%s*"[^"]*"', ""):gsub("%s+fill%s*=%s*'[^']*'", "")
    tag = tag:gsub('%s+stroke%s*=%s*"[^"]*"', ""):gsub("%s+stroke%s*=%s*'[^']*'", "")
    tag = tag:gsub('style%s*=%s*"([^"]*)"', function(st)
      st = st:gsub("fill%s*:[^;]*;?", ""):gsub("stroke%s*:[^;]*;?", "")
      st = st:gsub("^%s*;+", ""):gsub(";%s*$", "")
      if st:match("^%s*$") then return "" end
      return 'style="' .. st .. '"'
    end)
    tag = tag:gsub("style%s*=%s*'([^']*)'", function(st)
      st = st:gsub("fill%s*:[^;]*;?", ""):gsub("stroke%s*:[^;]*;?", "")
      st = st:gsub("^%s*;+", ""):gsub(";%s*$", "")
      if st:match("^%s*$") then return "" end
      return "style='" .. st .. "'"
    end)
    return tag
  end

  local function remove_attr(tag, name)
    tag = tag:gsub('%s+' .. name .. '%s*=%s*"[^"]*"', "")
    tag = tag:gsub("%s+" .. name .. "%s*=%s*'[^']*'", "")
    return tag
  end

  local function base_tag(tag)
    local base = strip_paint(tag)
    if base:match("/%s*>$") then
      base = base:gsub("/%s*>$", "")
    else
      base = base:gsub(">%s*$", "")
    end
    return base
  end

  local function path_data(tag)
    local d = attr(tag, "d")
    if not d then
      d = tag:match('d%s*=%s*"([^"]*)"') or tag:match("d%s*=%s*'([^']*)'")
    end
    return d or ""
  end

  local function tokenize_path(d)
    local out = {}
    local i, n = 1, #d
    while i <= n do
      local c = d:sub(i, i)
      if c:match("%s") or c == "," then
        i = i + 1
      elseif c:match("%a") then
        out[#out + 1] = { cmd = c }
        i = i + 1
      else
        local rest = d:sub(i)
        local num = rest:match("^[+-]?%d+%.?%d*[eE][+-]?%d+")
          or rest:match("^[+-]?%.%d+[eE][+-]?%d+")
          or rest:match("^[+-]?%d+%.?%d*")
          or rest:match("^[+-]?%.%d+")
        if not num then
          i = i + 1
        else
          out[#out + 1] = { num = tonumber(num) }
          i = i + #num
        end
      end
    end
    return out
  end

  -- Approximate bounding box from a path's command endpoints and control
  -- points; used to detect nested hole subpaths and to place clip splits.
  local function bbox_for_d(d)
    local toks = tokenize_path(d)
    local i = 1
    local cmd
    local cx, cy, sx, sy = 0, 0, 0, 0
    local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
    local any = false
    local function add(x, y)
      if x == nil or y == nil then return end
      if not any then
        minx, maxx, miny, maxy = x, x, y, y
        any = true
      else
        if x < minx then minx = x end
        if x > maxx then maxx = x end
        if y < miny then miny = y end
        if y > maxy then maxy = y end
      end
    end
    local function num()
      local t = toks[i]
      if t and t.num ~= nil then
        i = i + 1
        return t.num
      end
      return nil
    end
    while i <= #toks do
      local t = toks[i]
      if t.cmd then
        cmd = t.cmd
        i = i + 1
      end
      if not cmd then break end
      local rel = (cmd:lower() == cmd)
      local C = cmd:upper()
      if C == "Z" then
        cx, cy = sx, sy
        add(cx, cy)
        cmd = nil
      elseif C == "M" then
        local x, y = num(), num()
        if not x or not y then break end
        if rel then x, y = cx + x, cy + y end
        cx, cy, sx, sy = x, y, x, y
        add(x, y)
        cmd = rel and "l" or "L"
      elseif C == "L" then
        local x, y = num(), num()
        if not x or not y then break end
        if rel then x, y = cx + x, cy + y end
        cx, cy = x, y
        add(x, y)
      elseif C == "H" then
        local x = num()
        if not x then break end
        if rel then x = cx + x end
        cx = x
        add(cx, cy)
      elseif C == "V" then
        local y = num()
        if not y then break end
        if rel then y = cy + y end
        cy = y
        add(cx, cy)
      elseif C == "C" then
        local x1, y1, x2, y2, x, y = num(), num(), num(), num(), num(), num()
        if not x1 or not y1 or not x2 or not y2 or not x or not y then break end
        if rel then
          x1, y1 = cx + x1, cy + y1
          x2, y2 = cx + x2, cy + y2
          x, y = cx + x, cy + y
        end
        add(x1, y1); add(x2, y2); add(x, y)
        cx, cy = x, y
      elseif C == "S" or C == "Q" then
        local x1, y1, x, y = num(), num(), num(), num()
        if not x1 or not y1 or not x or not y then break end
        if rel then
          x1, y1 = cx + x1, cy + y1
          x, y = cx + x, cy + y
        end
        add(x1, y1); add(x, y)
        cx, cy = x, y
      elseif C == "T" then
        local x, y = num(), num()
        if not x or not y then break end
        if rel then x, y = cx + x, cy + y end
        add(x, y)
        cx, cy = x, y
      elseif C == "A" then
        local rx, ry, rot, large, sweep, x, y =
          num(), num(), num(), num(), num(), num(), num()
        if not x or not y then break end
        if rel then x, y = cx + x, cy + y end
        add(x, y)
        cx, cy = x, y
      else
        break
      end
    end
    if not any then return nil end
    return minx, miny, maxx, maxy, cx, cy
  end

  local function read_number_at(s, i)
    while i <= #s do
      local c = s:sub(i, i)
      if c:match("%s") or c == "," then i = i + 1 else break end
    end
    local rest = s:sub(i)
    local num = rest:match("^[+-]?%d+%.?%d*[eE][+-]?%d+")
      or rest:match("^[+-]?%.%d+[eE][+-]?%d+")
      or rest:match("^[+-]?%d+%.?%d*")
      or rest:match("^[+-]?%.%d+")
    if not num then return nil, i end
    return tonumber(num), i + #num
  end

  -- Split compound paths into subpaths and convert each relative moveto to an
  -- absolute one so independently colored subpaths keep their true positions.
  local function path_subpaths(d)
    local starts = {}
    local i = 1
    while i <= #d do
      local c = d:sub(i, i)
      if c == "M" or c == "m" then starts[#starts + 1] = i end
      i = i + 1
    end
    if #starts == 0 then
      local s = trim(d)
      if s == "" then return {} end
      return { s }
    end
    local subs = {}
    local curx, cury = 0, 0
    for j = 1, #starts do
      local s = starts[j]
      local e = (starts[j + 1] or (#d + 1)) - 1
      local sub = trim(d:sub(s, e))
      if sub ~= "" then
        local converted = sub
        if sub:sub(1, 1) == "m" then
          local dx, i2 = read_number_at(sub, 2)
          local dy, i3 = read_number_at(sub, i2 or 2)
          if dx and dy then
            local ax, ay = curx + dx, cury + dy
            local rest = sub:sub(i3)
            local sep = rest:match("^[%s,]*") or ""
            local after = rest:sub(#sep + 1)
            if after == "" then
              converted = string.format("M %.6f %.6f", ax, ay)
            elseif after:match("^%a") then
              converted = string.format("M %.6f %.6f %s", ax, ay, after)
            else
              converted = string.format("M %.6f %.6f l %s", ax, ay, after)
            end
          end
        end
        subs[#subs + 1] = converted
        local _, _, _, _, ex, ey = bbox_for_d(converted)
        if ex and ey then curx, cury = ex, ey end
      end
    end
    return subs
  end

  local function union_bbox(subs)
    local minx, miny, maxx, maxy
    for _, sub in ipairs(subs) do
      local a, b, c, d = bbox_for_d(sub)
      if a then
        if not minx then
          minx, miny, maxx, maxy = a, b, c, d
        else
          if a < minx then minx = a end
          if b < miny then miny = b end
          if c > maxx then maxx = c end
          if d > maxy then maxy = d end
        end
      end
    end
    return minx, miny, maxx, maxy
  end

  -- Keep nested subpaths (holes/counters) with their container so even-odd
  -- fills stay intact; disjoint subpaths become separately colorable groups.
  local function group_subpaths(subs, filled)
    if not filled or #subs <= 1 then
      local groups = {}
      for i, sub in ipairs(subs) do groups[i] = { d = sub } end
      return groups
    end
    local boxes = {}
    for i, sub in ipairs(subs) do
      local a, b, c, d = bbox_for_d(sub)
      if a then
        boxes[i] = { minx = a, miny = b, maxx = c, maxy = d,
          area = (c - a) * (d - b) }
      end
    end
    local parent = {}
    for i = 1, #subs do
      local bi = boxes[i]
      if bi and bi.area > 0 then
        local best, best_area = nil, math.huge
        for j = 1, #subs do
          local bj = boxes[j]
          if j ~= i and bj and bj.area > bi.area * 1.02 then
            local eps = 0.25
            if bj.minx <= bi.minx + eps and bj.miny <= bi.miny + eps and
               bj.maxx >= bi.maxx - eps and bj.maxy >= bi.maxy - eps and
               bj.area < best_area then
              best = j
              best_area = bj.area
            end
          end
        end
        parent[i] = best
      end
    end
    local groups, by_root = {}, {}
    for i = 1, #subs do
      local r = i
      local guard = 0
      while parent[r] and guard < 32 do
        r = parent[r]
        guard = guard + 1
      end
      local g = by_root[r]
      if not g then
        g = { d = "" }
        by_root[r] = g
        groups[#groups + 1] = g
      end
      if g.d ~= "" then g.d = g.d .. " " end
      g.d = g.d .. subs[i]
    end
    return groups
  end

  local function gradient_map()
    local raw = {}
    local function collect(tag)
      for attrs, body in text:gmatch("<" .. tag .. "([^>]*)>(.-)</" .. tag .. ">") do
        local id = attr(attrs, "id")
        if not id then
          id = attrs:match('id%s*=%s*"([^"]*)"') or attrs:match("id%s*=%s*'([^']*)'")
        end
        if id then
          local hx = body:match("#(%x%x%x%x%x%x)")
          local href = attrs:match('xlink:href%s*=%s*"#([^"]*)"')
            or attrs:match('href%s*=%s*"#([^"]*)"')
            or attrs:match("xlink:href%s*=%s*'#([^']*)'")
            or attrs:match("href%s*=%s*'#([^']*)'")
          raw[id] = {
            hex = hx and ("#" .. hx:lower()) or nil,
            href = href,
          }
        end
      end
    end
    collect("linearGradient")
    collect("radialGradient")
    local out = {}
    for _ = 1, 8 do
      local changed = false
      for id, g in pairs(raw) do
        if not out[id] then
          if g.hex then
            out[id] = g.hex
            changed = true
          elseif g.href and out[g.href] then
            out[id] = out[g.href]
            changed = true
          end
        end
      end
      if not changed then break end
    end
    return out
  end

  local grads = gradient_map()

  local function resolve_color(v)
    if not v or v == "none" then return nil end
    local id = v:match("url%(%s*#?([^)%s]+)%s*%)")
    if id then
      return grads[id] or "#000000"
    end
    local hx = v:match("#(%x%x%x%x%x%x)")
    if hx then return "#" .. hx:lower() end
    local hx3 = v:match("#(%x%x%x)$")
    if hx3 then
      return "#" .. hx3:sub(1, 1):rep(2) .. hx3:sub(2, 2):rep(2) .. hx3:sub(3, 3):rep(2):lower()
    end
    return v:lower()
  end

  local shape_names = {
    path = true, circle = true, ellipse = true, rect = true,
    polygon = true, polyline = true, line = true,
  }

  -- Skip non-rendered definition/metadata blocks.
  local skip_ranges = {}
  for _, which in ipairs({ "defs", "metadata", "style" }) do
    local p = 1
    while true do
      local a, ae = text:find("<" .. which .. "[%s>]", p)
      if not a then break end
      local gt = text:find(">", ae, true)
      if not gt then break end
      if gt > ae then
        -- self-closing tags are not containers
      end
      local cs, ce = text:find("</" .. which .. ">", gt + 1, true)
      if not cs then break end
      skip_ranges[#skip_ranges + 1] = { a, ce }
      p = ce + 1
    end
  end
  table.sort(skip_ranges, function(a, b) return a[1] < b[1] end)

  local function in_skip(pos)
    for _, r in ipairs(skip_ranges) do
      if pos >= r[1] and pos <= r[2] then return r[2] end
      if r[1] > pos then break end
    end
    return nil
  end

  local shapes = {}
  local edits = {}
  local ctx_stack = { { fill = "#000000", stroke = "none" } }
  local root_seen = false
  local pos = 1

  while pos <= #text do
    local lt = text:find("<", pos, true)
    if not lt then break end
    local skip_end = in_skip(lt)
    if skip_end then
      pos = skip_end + 1
    else
      local nxt = text:sub(lt + 1, lt + 1)
      if nxt == "!" or nxt == "?" then
        if text:sub(lt, lt + 3) == "<!--" then
          local ce = text:find("-->", lt + 4, true)
          pos = ce and (ce + 3) or (#text + 1)
        else
          local gt = text:find(">", lt, true)
          pos = gt and (gt + 1) or (#text + 1)
        end
      elseif nxt == "/" then
        local name, gt = text:match("^</([%w:_%-]+)", lt)
        if not name then
          gt = text:find(">", lt, true)
          pos = gt and (gt + 1) or (#text + 1)
        else
          gt = text:find(">", lt, true)
          if name == "g" and #ctx_stack > 1 then
            table.remove(ctx_stack)
          end
          pos = gt and (gt + 1) or (#text + 1)
        end
      else
        local name = text:match("^<([%w:_%-]+)", lt)
        local gt = text:find(">", lt, true)
        if not name or not gt then
          pos = lt + 1
        else
          local tag = text:sub(lt, gt)
          local selfclosing = tag:match("/%s*>$") ~= nil
          if name == "svg" and not root_seen then
            root_seen = true
            local own = tag_paint(tag)
            local base = ctx_stack[1]
            base.fill = clean_val(own.fill_style or own.fill) or base.fill
            base.stroke = clean_val(own.stroke_style or own.stroke) or base.stroke
          elseif name == "g" then
            local base = ctx_stack[#ctx_stack]
            local own = tag_paint(tag)
            local nctx = {
              fill = clean_val(own.fill_style or own.fill) or base.fill,
              stroke = clean_val(own.stroke_style or own.stroke) or base.stroke,
            }
            local newg = strip_paint(tag)
            if newg ~= tag then
              edits[#edits + 1] = { s = lt, e = gt, text = newg }
            end
            if not selfclosing then ctx_stack[#ctx_stack + 1] = nctx end
          elseif shape_names[name] then
            local base = ctx_stack[#ctx_stack]
            local own = tag_paint(tag)
            local fill_val = clean_val(own.fill_style or own.fill) or base.fill
            local stroke_val = clean_val(own.stroke_style or own.stroke) or base.stroke
            local fill_color = resolve_color(fill_val)
            local stroke_color = resolve_color(stroke_val)
            local has_fill = fill_val ~= "none" and fill_color ~= nil
            local has_stroke = stroke_val ~= "none" and stroke_color ~= nil
            if has_fill or has_stroke then
              local elem_e = gt
              if not selfclosing then
                local cs, ce = text:find("</" .. name .. ">", gt + 1, true)
                if cs then elem_e = ce end
              end
              shapes[#shapes + 1] = {
                s = lt,
                e = elem_e,
                tag = tag,
                name = name,
                has_fill = has_fill,
                has_stroke = has_stroke,
                color = has_fill and fill_color or stroke_color,
              }
            end
          end
          pos = gt + 1
        end
      end
    end
  end

  if #shapes == 0 then return text end

  local counts, first, order = {}, {}, {}
  for i, sh in ipairs(shapes) do
    local c = sh.color
    if not counts[c] then
      counts[c] = 0
      first[c] = i
      order[#order + 1] = c
    end
    counts[c] = counts[c] + 1
  end
  table.sort(order, function(a, b)
    if counts[a] ~= counts[b] then return counts[a] > counts[b] end
    return first[a] < first[b]
  end)
  local color_tone = {}
  if #order >= 2 then
    for i, c in ipairs(order) do
      color_tone[c] = i == 1 and t1 or (i == 2 and t2 or t3)
    end
  end

  local function tone_for(index)
    local idx = ((index - 1) % 3) + 1
    if idx == 1 then return t1 elseif idx == 2 then return t2 else return t3 end
  end

  local clip_defs = {}

  local function build_path_tag(sh, d, tone)
    local base = base_tag(sh.tag)
    base = remove_attr(base, "d")
    base = remove_attr(base, "id")
    local fill = sh.has_fill and tone or "none"
    local stroke = sh.has_stroke and tone or "none"
    return base .. ' d="' .. d .. '" fill="' .. fill .. '" stroke="' .. stroke .. '"/>'
  end

  local function build_clipped_pair(sh)
    local minx, miny, maxx, maxy
    if sh.name == "path" then
      local subs = path_subpaths(path_data(sh.tag))
      minx, miny, maxx, maxy = union_bbox(subs)
    end
    if not minx then
      local vb = text:match('viewBox%s*=%s*"([^"]*)"') or text:match("viewBox%s*=%s*'([^']*)'")
      local vx, vy, vw, vh = 0, 0, 48, 48
      if vb then
        local a, b, c, d = vb:match("^%s*([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)")
        if a then vx, vy, vw, vh = tonumber(a), tonumber(b), tonumber(c), tonumber(d) end
      end
      minx, miny, maxx, maxy = vx, vy, vx + vw, vy + vh
    end
    local pad = 2
    local vertical = (maxx - minx) >= (maxy - miny)
    local rect_a, rect_b
    if vertical then
      local mid = (minx + maxx) / 2
      rect_a = string.format(
        '<rect x="%.3f" y="%.3f" width="%.3f" height="%.3f"/>',
        minx - pad, miny - pad, mid - (minx - pad), (maxy - miny) + 2 * pad)
      rect_b = string.format(
        '<rect x="%.3f" y="%.3f" width="%.3f" height="%.3f"/>',
        mid, miny - pad, maxx + pad - mid, (maxy - miny) + 2 * pad)
    else
      local mid = (miny + maxy) / 2
      rect_a = string.format(
        '<rect x="%.3f" y="%.3f" width="%.3f" height="%.3f"/>',
        minx - pad, miny - pad, (maxx - minx) + 2 * pad, mid - (miny - pad))
      rect_b = string.format(
        '<rect x="%.3f" y="%.3f" width="%.3f" height="%.3f"/>',
        minx - pad, mid, (maxx - minx) + 2 * pad, maxy + pad - mid)
    end
    clip_defs[#clip_defs + 1] = string.format(
      '<defs><clipPath id="sigToneClipA">%s</clipPath><clipPath id="sigToneClipB">%s</clipPath></defs>',
      rect_a, rect_b)
    local base = base_tag(sh.tag)
    base = remove_attr(base, "id")
    local function copy(tone, clip_id)
      local fill = sh.has_fill and tone or "none"
      local stroke = sh.has_stroke and tone or "none"
      return base .. ' fill="' .. fill .. '" stroke="' .. stroke ..
        '" clip-path="url(#' .. clip_id .. ')"/>'
    end
    return copy(t1, "sigToneClipA") .. copy(t2, "sigToneClipB")
  end

  if #shapes >= 2 then
    for i = #shapes, 1, -1 do
      local sh = shapes[i]
      local tone
      if #order >= 2 then
        tone = color_tone[sh.color] or t3
      else
        tone = tone_for(i)
      end
      local base = base_tag(sh.tag)
      base = remove_attr(base, "id")
      local fill = sh.has_fill and tone or "none"
      local stroke = sh.has_stroke and tone or "none"
      edits[#edits + 1] = {
        s = sh.s,
        e = sh.e,
        text = base .. ' fill="' .. fill .. '" stroke="' .. stroke .. '"/>',
      }
    end
  else
    local sh = shapes[1]
    local replaced = false
    if sh.name == "path" then
      local subs = path_subpaths(path_data(sh.tag))
      if #subs >= 2 then
        local groups = group_subpaths(subs, sh.has_fill)
        if #groups >= 2 then
          local out = {}
          for gi, g in ipairs(groups) do
            out[#out + 1] = build_path_tag(sh, g.d, tone_for(gi))
          end
          edits[#edits + 1] = { s = sh.s, e = sh.e, text = table.concat(out) }
          replaced = true
        end
      end
    end
    if not replaced then
      edits[#edits + 1] = { s = sh.s, e = sh.e, text = build_clipped_pair(sh) }
    end
  end

  -- Old shading gradients are no longer referenced by any visible shape; drop
  -- them so the SVG truly contains only its two or three flat tone colours.
  table.sort(edits, function(a, b) return a.s > b.s end)
  for _, ed in ipairs(edits) do
    text = text:sub(1, ed.s - 1) .. ed.text .. text:sub(ed.e + 1)
  end

  if #clip_defs > 0 then
    local close = text:find("</svg>", 1, true)
    if close then
      text = text:sub(1, close - 1) .. table.concat(clip_defs) .. text:sub(close)
    end
  end

  text = text:gsub("<linearGradient[^>]*/>", "")
  text = text:gsub("<radialGradient[^>]*/>", "")
  text = text:gsub("<linearGradient[^>]*>(.-)</linearGradient>", "")
  text = text:gsub("<radialGradient[^>]*>(.-)</radialGradient>", "")
  return text
end


-- Sharpen the Candy line language: thinner strokes, crisp flat caps and miter
-- joins, and much squarer rounded corners. Keeps solid logo fills intact.
local function format_scaled(num, factor, min_value, max_value)
  local n = tonumber(num)
  if not n then return num end
  local v = n * factor
  if min_value and v < min_value then v = min_value end
  if max_value and v > max_value then v = max_value end
  local out = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
  if out == "" then out = "0" end
  return out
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

function M.remove_edge_filter(text)
  if type(text) ~= "string" or text == "" then return text end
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

-- Filled Candy icons carry their line weight in path geometry rather than
-- stroke-width, so add a subtle librsvg-compatible erosion filter to thin and
-- crisp them up too. Stroke-based icons are already thinned via stroke-width
-- and are skipped so they do not become noticeably thinner than filled icons.
function M.add_edge_filter(text)
  if type(text) ~= "string" or text == "" then return text end
  if text:find('id="signal-edge"', 1, true) or
     text:find("id='signal-edge'", 1, true) then
    return text
  end
  if text:find("<image", 1, true) then return text end
  if has_visible_stroke(text) then return text end
  local s = text:find("<svg", 1, true)
  if not s then return text end
  local gt = text:find(">", s, true)
  if not gt then return text end
  if text:sub(gt - 1, gt) == "/>" then return text end
  local close = text:find("</svg>", gt + 1, true)
  if not close then return text end
  local defs = '<defs><filter id="signal-edge" x="-8%" y="-8%" width="116%" ' ..
    'height="116%" color-interpolation-filters="sRGB">' ..
    '<feMorphology operator="erode" radius="0.24"/></filter></defs>'
  return text:sub(1, gt) .. defs .. '<g filter="url(#signal-edge)">' ..
    text:sub(gt + 1, close - 1) .. "</g>" .. text:sub(close)
end

-- Normalize all stroke widths in an icon to a common effective line weight at
-- 48px, preserving relative hierarchy between main and detail strokes.
function M.normalize_stroke_widths(text, target)
  if type(text) ~= "string" or text == "" then return text end
  target = tonumber(target) or 2.1
  local vals = {}
  local function collect(v)
    local n = tonumber(v)
    if n and n > 0 and n < 100 then vals[#vals + 1] = n end
  end
  for v in text:gmatch('stroke%-width%s*=%s*"([%d%.]+)') do collect(v) end
  for v in text:gmatch("stroke%-width%s*=%s*'([%d%.]+)") do collect(v) end
  for v in text:gmatch("stroke%-width%s*:%s*([%d%.]+)") do collect(v) end
  if #vals == 0 then return text end
  table.sort(vals)
  local median = vals[math.floor((#vals + 1) / 2)]
  local vbmax = 48
  local root_tag = text:match("<svg[^>]*>") or ""
  local vb = root_tag:match('viewBox%s*=%s*"([^"]*)"') or
    root_tag:match("viewBox%s*=%s*'([^']*)'")
  if vb then
    local _, _, w, h = vb:match("^%s*([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)[%s,]+([%-%d%.]+)")
    w, h = tonumber(w), tonumber(h)
    if w or h then vbmax = math.max(w or 0, h or 0) end
  else
    local w = tonumber(root_tag:match('%swidth%s*=%s*"([%d%.]+)"') or "")
    local h = tonumber(root_tag:match('%sheight%s*=%s*"([%d%.]+)"') or "")
    if w or h then vbmax = math.max(w or 0, h or 0) end
  end
  if vbmax <= 0 then vbmax = 48 end
  local effective = median * 48 / vbmax
  local factor = target / effective
  local max_width = math.max(20, vbmax * 4)
  text = text:gsub('(stroke%-width%s*=%s*")([%d%.]+)(%a*)(")',
    function(pre, n, unit, post)
      return pre .. format_scaled(n, factor, 0.001, max_width) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*=%s*')([%d%.]+)(%a*)(')",
    function(pre, n, unit, post)
      return pre .. format_scaled(n, factor, 0.001, max_width) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*:%s*)([%d%.]+)(%a*)",
    function(pre, n, unit)
      return pre .. format_scaled(n, factor, 0.001, max_width) .. unit
    end)
  return text
end

local function tag_paint(tag, prop)
  local value = tag:match(prop .. '%s*=%s*"([^"]*)"') or
    tag:match(prop .. "%s*=%s*'([^']*)'")
  if value then return U.trim(value) end
  local style = tag:match('style%s*=%s*"([^"]*)"') or
    tag:match("style%s*=%s*'([^']*)'")
  if not style then return nil end
  value = style:match("[;%s]" .. prop .. "%s*:%s*([^;]+)") or
    style:match("^%s*" .. prop .. "%s*:%s*([^;]+)")
  return value and U.trim(value) or nil
end

local function is_paint(value)
  return value and value ~= "" and value ~= "none" and
    value ~= "transparent" and value ~= "inherit"
end

-- Adaptive weight tuning adds a same-color stroke to many filled shapes to
-- compensate for its erosion filter. The tray renderer removes that filter (so
-- 16px icons do not lose alpha), so drop those added strokes and let filled
-- glyphs keep their designed shape weight.
local function strip_filled_strokes(text)
  local shapes = {
    path = true, rect = true, circle = true, ellipse = true,
    line = true, polyline = true, polygon = true,
  }
  return (text:gsub("<(%a+)([^>]*)>", function(name, attrs)
    if not shapes[name:lower()] then return "<" .. name .. attrs .. ">" end
    if not is_paint(tag_paint(attrs, "fill")) or
       not is_paint(tag_paint(attrs, "stroke")) then
      return "<" .. name .. attrs .. ">"
    end
    attrs = attrs:gsub('%s+stroke%s*=%s*"[^"]*"', "")
    attrs = attrs:gsub("%s+stroke%s*=%s*'[^']*'", "")
    attrs = attrs:gsub('%s+stroke%-width%s*=%s*"[^"]*"', "")
    attrs = attrs:gsub("%s+stroke%-width%s*=%s*'[^']*'", "")
    attrs = attrs:gsub('(style%s*=%s*")([^"]*)(")', function(pre, style, post)
      style = style:gsub("(^|;)%s*stroke%s*:[^;]*", "%1")
      style = style:gsub("(^|;)%s*stroke%-width%s*:[^;]*", "%1")
      return pre .. style .. post
    end)
    attrs = attrs:gsub("(style%s*=%s*')([^']*)(')", function(pre, style, post)
      style = style:gsub("(^|;)%s*stroke%s*:[^;]*", "%1")
      style = style:gsub("(^|;)%s*stroke%-width%s*:[^;]*", "%1")
      return pre .. style .. post
    end)
    return "<" .. name .. attrs .. ">"
  end))
end

local function scale_stroke_widths(text, factor)
  text = text:gsub('(stroke%-width%s*=%s*")([%d%.]+)(%a*)(")',
    function(pre, n, unit, post)
      return pre .. format_scaled(n, factor, 0.001, 100000) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*=%s*')([%d%.]+)(%a*)(')",
    function(pre, n, unit, post)
      return pre .. format_scaled(n, factor, 0.001, 100000) .. unit .. post
    end)
  text = text:gsub("(stroke%-width%s*:%s*)([%d%.]+)(%a*)",
    function(pre, n, unit)
      return pre .. format_scaled(n, factor, 0.001, 100000) .. unit
    end)
  return text
end

-- Convert a generated Signal SVG to a fixed single-color tray icon. Dark mode
-- uses the light glyph and light mode the dark glyph; these are generated once
-- into source assets and never recolored per wallpaper palette.
function M.tray_svg(text, mode)
  if type(text) ~= "string" or text == "" then return text end
  mode = mode == "light" and "light" or "dark"
  local color = M.TRAY_COLORS[mode]
  text = M.remove_edge_filter(text)
  text = text:gsub('%s+filter%s*=%s*"url%(#signal%-edge%)"', "")
  text = text:gsub("#(%x%x%x%x%x%x)", function() return color end)
  text = text:gsub("#(%x%x%x)(%f[^%x])", function(_, suffix)
    return color .. suffix
  end)
  text = text:gsub("rgb%(%s*%d+%s*,%s*%d+%s*,%s*%d+%s*%)", color)
  local function paint_value(v)
    v = tostring(v or ""):match("^%s*(.-)%s*$")
    if v == "" or v == "none" or v == "transparent" or v == "inherit" then
      return v
    end
    return color
  end
  text = text:gsub('(fill%s*=%s*")([^"]*)(")', function(a, v, b)
    return a .. paint_value(v) .. b
  end)
  text = text:gsub("(fill%s*=%s*')([^']*)(')", function(a, v, b)
    return a .. paint_value(v) .. b
  end)
  text = text:gsub('(stroke%s*=%s*")([^"]*)(")', function(a, v, b)
    return a .. paint_value(v) .. b
  end)
  text = text:gsub("(stroke%s*=%s*')([^']*)(')", function(a, v, b)
    return a .. paint_value(v) .. b
  end)
  text = text:gsub("(fill%s*:%s*)([^;\"']+)", function(a, v)
    return a .. paint_value(v)
  end)
  text = text:gsub("(stroke%s*:%s*)([^;\"']+)", function(a, v)
    return a .. paint_value(v)
  end)
  text = text:gsub('(stop%-color%s*=%s*")([^"]*)(")', function(a, _, b)
    return a .. color .. b
  end)
  text = text:gsub("(stop%-color%s*=%s*')([^']*)(')", function(a, _, b)
    return a .. color .. b
  end)
  text = strip_filled_strokes(text)
  text = scale_stroke_widths(text, M.TRAY_STROKE_SCALE)
  return text
end

-- Build Signal-Tray-Dark/Light from the installed base themes. Run once when
-- building/packaging the bundled icon theme; never during wallpaper switching.
function M.build_tray_variants(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local root = S.HOME .. "/.local/share/icons"
  local version = M.version()
  for _, mode in ipairs({ "dark", "light" }) do
    local src = root .. "/" .. M.NAMES[mode]
    local dest = root .. "/" .. M.TRAY_NAMES[mode]
    if dry_run then
      log("would build " .. M.TRAY_NAMES[mode] .. " from " .. M.NAMES[mode])
    else
      if not U.exists(src .. "/index.theme") then
        return false, "missing base icon theme for " .. M.TRAY_NAMES[mode]
      end
      local marker = U.trim(U.read(dest .. "/.signal-version") or "")
      if marker ~= version or not U.exists(dest .. "/index.theme") then
        U.rm(dest)
        local ok, _, out = U.run("cp -a " .. U.shell_quote(src) .. " " ..
          U.shell_quote(dest), { log = "/dev/null" })
        if not ok then
          return false, "could not copy " .. M.NAMES[mode] .. " for tray theme: " ..
            U.truncate(out or "", 200)
        end
        local p = io.popen("find " .. U.shell_quote(dest) ..
          " -type f -name '*.svg' -print0 2>/dev/null")
        local count = 0
        if p then
          local data = p:read("*a") or ""
          p:close()
          local pos = 1
          while pos <= #data do
            local z = data:find("\0", pos, true)
            local path
            if z then path = data:sub(pos, z - 1); pos = z + 1
            else path = data:sub(pos); pos = #data + 1 end
            if path ~= "" then
              local text = U.read(path)
              if text then
                U.write(path, M.tray_svg(text, mode))
                count = count + 1
              end
            end
          end
        end
        U.rm(dest .. "/.github")
        local index = U.read(dest .. "/index.theme") or ""
        index = index:gsub("Name=[^\n]*", "Name=" .. M.TRAY_NAMES[mode], 1)
        index = index:gsub("Comment=[^\n]*",
          "Fixed single-color tray icons for Signal (" .. mode .. " appearance)", 1)
        index = index:gsub("FollowsColorScheme=true", "FollowsColorScheme=false", 1)
        U.write(dest .. "/index.theme", index)
        os.remove(dest .. "/icon-theme.cache")
        U.write(dest .. "/.signal-version", version .. "\n")
        U.run("gtk-update-icon-cache -q " .. U.shell_quote(dest) ..
          " >/dev/null 2>&1 || true", { log = "/dev/null" })
        log(string.format("built %s (%d SVGs)", M.TRAY_NAMES[mode], count))
      else
        log(M.TRAY_NAMES[mode] .. ": already built (" .. version .. ")")
      end
    end
  end
  return true
end

function M.sharpen_svg(text)
  if type(text) ~= "string" then return text end
  text = M.normalize_stroke_widths(text, 2.1)
  -- Crisp square ends and sharp corners instead of rounded caps/joins.
  text = text:gsub('(stroke%-linecap%s*=%s*)"[^"]*"', '%1"butt"')
  text = text:gsub("(stroke%-linecap%s*=%s*)'[^']*'", "%1'butt'")
  text = text:gsub("(stroke%-linejoin%s*=%s*)\"[^\"]*\"", '%1"miter"')
  text = text:gsub("(stroke%-linejoin%s*=%s*)'[^']*'", "%1'miter'")
  text = text:gsub("(stroke%-linecap%s*:%s*)[%w%-]+", "%1butt")
  text = text:gsub("(stroke%-linejoin%s*:%s*)[%w%-]+", "%1miter")
  -- Much squarer corners on rounded rects; keep tiny radii small.
  text = text:gsub('((%s)rx%s*=%s*")([%d%.]+)(")',
    function(pre, space, n, post)
      return pre .. format_scaled(n, 0.3, 0, 1) .. post
    end)
  text = text:gsub("((%s)rx%s*=%s*')([%d%.]+)(')",
    function(pre, space, n, post)
      return pre .. format_scaled(n, 0.3, 0, 1) .. post
    end)
  text = text:gsub('((%s)ry%s*=%s*")([%d%.]+)(")',
    function(pre, space, n, post)
      return pre .. format_scaled(n, 0.3, 0, 1) .. post
    end)
  text = text:gsub("((%s)ry%s*=%s*')([%d%.]+)(')",
    function(pre, space, n, post)
      return pre .. format_scaled(n, 0.3, 0, 1) .. post
    end)
  return M.add_edge_filter(text)
end

-- Muted synthwave folder palette (hue degrees); colour variants keep their
-- identity while staying in the same dusty low-saturation family.
local FOLDER_HUES = {
  default = 356, home = 356, open = 356, symbolic = 356,
  documents = 30, document = 30, text = 30, templates = 184,
  download = 192, downloads = 192, cloud = 192, publicshare = 192,
  pictures = 350, picture = 350, images = 350, image = 350,
  music = 225, sound = 225, audio = 225,
  videos = 356, video = 356,
  desktop = 214, mail = 214, network = 194, recent = 184,
  favorites = 44, favorite = 44, starred = 44, important = 4,
  add = 192, temp = 356, root = 356, print = 356,
  black = 210, grey = 210, gray = 210, blue = 214, cyan = 192,
  green = 172, magenta = 190, orange = 26, red = 358, yellow = 46,
  brown = 22, violet = 214, gdrive = 184, locked = 4,
  script = 184, deb = 4, appimage = 172, android = 172,
}

local function emblem_path(d, stroke, sw)
  return string.format(
    '  <path d="%s" fill="none" stroke="%s" stroke-width="%.1f" stroke-linecap="butt" stroke-linejoin="miter" stroke-miterlimit="2"/>',
    d, stroke, sw or 2.0)
end

-- Folder emblems are authored around (24, 27), then scaled into a compact
-- optical box centred in the folder body at (24, 26).
local FOLDER_EMBLEMS = {
  download = function(stroke, sw)
    return emblem_path("M24 20V34 M18 28L24 34L30 28", stroke, sw)
  end,
  documents = function(stroke, sw)
    return emblem_path("M18 20H27L30 23V34H18Z M27 20V23H30 M21 26H27 M21 30H27",
      stroke, sw)
  end,
  templates = function(stroke, sw)
    return emblem_path("M18 20H27L30 23V34H18Z M27 20V23H30 M21 26H26 M21 30H26",
      stroke, sw)
  end,
  text = function(stroke, sw)
    return emblem_path("M18 20H27L30 23V34H18Z M21 26H27 M21 30H25",
      stroke, sw)
  end,
  pictures = function(stroke, sw)
    return emblem_path("M16 20H32V34H16Z M17 32L22 27L25.5 30.5L28.5 27.5L31 30",
      stroke, sw) ..
      string.format('\n  <circle cx="28" cy="24" r="1.4" fill="%s"/>', stroke)
  end,
  music = function(stroke, sw)
    return emblem_path("M21.5 33.5V21.5L30.5 19.5V31.5", stroke, sw) ..
      string.format('\n  <ellipse cx="19" cy="33.5" rx="2.5" ry="1.9" fill="%s"/>', stroke) ..
      string.format('\n  <ellipse cx="28" cy="31.5" rx="2.5" ry="1.9" fill="%s"/>', stroke)
  end,
  videos = function(stroke, sw)
    return emblem_path("M18 20L30 27L18 34Z", stroke, sw)
  end,
  desktop = function(stroke, sw)
    return emblem_path("M16 20H32V31H16Z M24 31V34 M19 34H29", stroke, sw)
  end,
  home = function(stroke, sw)
    return emblem_path("M16 27L24 20L32 27V34H27V29H21V34H16Z", stroke, sw)
  end,
  recent = function(stroke, sw)
    return emblem_path(
      "M17 27a7 7 0 1 0 14 0a7 7 0 1 0 -14 0 M24 23V27L27 29",
      stroke, sw)
  end,
  favorites = function(stroke, sw)
    return emblem_path(
      "M24 20l2 4.5 5 .7-3.6 3.5.8 5-4.2-2.2-4.2 2.2.8-5-3.6-3.5 5-.7z",
      stroke, sw)
  end,
  important = function(stroke, sw)
    return emblem_path("M24 21V28", stroke, sw) ..
      string.format('\n  <circle cx="24" cy="33" r="1.4" fill="%s"/>', stroke)
  end,
  add = function(stroke, sw)
    return emblem_path("M24 20V34 M17 27H31", stroke, sw)
  end,
  publicshare = function(stroke, sw)
    return emblem_path(
      "M17 27a7 7 0 1 0 14 0a7 7 0 1 0 -14 0 M24 20a3 7 0 0 0 0 14 M24 20a3 7 0 0 1 0 14 M17 27H31",
      stroke, sw)
  end,
  mail = function(stroke, sw)
    return emblem_path("M16 21H32V33H16Z M17 22L24 27L31 22", stroke, sw)
  end,
  network = function(stroke, sw)
    return emblem_path(
      "M17 27a7 7 0 1 0 14 0a7 7 0 1 0 -14 0 M17 27H31 M24 20c4 4 4 10 0 14 M24 20c-4 4-4 10 0 14",
      stroke, sw)
  end,
}

local function folder_hue(name)
  local key = name:gsub("^folder%-?", ""):gsub("%.svg$", "")
  if FOLDER_HUES[key] then return FOLDER_HUES[key] end
  for suffix, hue in pairs(FOLDER_HUES) do
    if key:find(suffix, 1, true) then return hue end
  end
  return FOLDER_HUES.default
end

local function folder_emblem(name, stroke, sw)
  local key = name:gsub("^folder%-?", ""):gsub("%.svg$", "")
  for suffix, fn in pairs(FOLDER_EMBLEMS) do
    if key == suffix or key:sub(1, #suffix) == suffix or
       key:sub(-#suffix) == suffix then
      return fn(stroke, sw)
    end
  end
  return ""
end

function M.folder_svg(name, mode, size)
  local tones = M.TONES[mode] or M.TONES.dark
  local back, emblem_color = tones[2], tones[3]
  local sw = size <= 16 and 2.6 or 2.0
  local emblem_sw = size <= 16 and 2.8 or 2.2
  local emblem = folder_emblem(name, emblem_color, emblem_sw)
  local emblem_group = ""
  if emblem ~= "" then
    emblem_group = string.format(
      '  <g transform="translate(24 26) scale(0.64) translate(-24 -27)">\n%s\n  </g>\n',
      emblem)
  end
  return string.format([[<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 48 48">
  <path d="M4 5H18L22 9H44V43H4Z" fill="none" stroke="%s" stroke-width="%.1f" stroke-linecap="butt" stroke-linejoin="miter"/>
%s</svg>
]], size, size, back, sw, emblem_group)
end

local function stroke_path(d, color, width)
  return string.format(
    '<path d="%s" fill="none" stroke="%s" stroke-width="%.1f" stroke-linecap="butt" stroke-linejoin="miter" stroke-miterlimit="2"/>\n',
    d, color, width or 2.0)
end

function M.mimetype_svg(name, mode)
  local tones = M.TONES[mode] or M.TONES.dark
  local back, front, detail = tones[2], tones[1], tones[3]
  local key = tostring(name or ""):gsub("%.svg$", ""):lower()
  local gsw = 1.5
  local glyph
  if key:find("audio", 1, true) then
    glyph = stroke_path("M-1.5 4V-3L5 -4.4V2.6", front, gsw) ..
      string.format('<circle cx="-3.3" cy="4" r="1.9" fill="%s"/>\n', detail) ..
      string.format('<circle cx="3.2" cy="2.6" r="1.9" fill="%s"/>\n', detail)
  elseif key:find("video", 1, true) then
    glyph = stroke_path("M-4.8 -4.5L4.7 0L-4.8 4.5Z", front, gsw)
  elseif key:find("image", 1, true) then
    glyph = stroke_path("M-5 -4H5V4H-5Z M-4 3L-1.5 0.5L0.5 2.5L2.5 0.5L4 2.5", front, gsw) ..
      string.format('<circle cx="2.5" cy="-2" r="1.1" fill="%s"/>\n', detail)
  elseif key:find("spreadsheet", 1, true) then
    glyph = stroke_path(
      "M-5 -4.5H5V4.5H-5Z M-5 -1.5H5 M-5 1.5H5 M-1.7 -4.5V4.5 M1.7 -4.5V4.5",
      front, gsw)
  elseif key:find("sqlite", 1, true) then
    glyph = stroke_path(
      "M-4.5 -2.8C-4.5 -4.2 4.5 -4.2 4.5 -2.8V3.2C4.5 4.6 -4.5 4.6 -4.5 3.2Z M-4.5 -2.8C-4.5 -1.4 4.5 -1.4 4.5 -2.8 M-4.5 0.2C-4.5 1.6 4.5 1.6 4.5 0.2",
      front, gsw)
  elseif key:find("partial%-download") or key:find("bittorrent", 1, true) then
    glyph = stroke_path("M0 -5V4 M-4 0L0 4L4 0", front, gsw)
  elseif key:find("iso", 1, true) then
    glyph = stroke_path("M-4.8 0a4.8 4.8 0 1 0 9.6 0a4.8 4.8 0 1 0 -9.6 0", front, gsw) ..
      string.format('<circle cx="0" cy="0" r="1.6" fill="%s"/>\n', detail)
  elseif key:find("executable", 1, true) then
    glyph = stroke_path("M1 -5L-4 0.5H0L-1 5L4 -0.5H0Z", front, gsw)
  elseif key:find("zip", 1, true) or key:find("tar", 1, true) or
         key:find("deb", 1, true) or key:find("rpm", 1, true) or
         key:find("octet%-stream", 1, true) or key:find("appimage", 1, true) then
    glyph = stroke_path(
      "M-4.5 -4.5H4.5V4.5H-4.5Z M0 -4.5V4.5 M-2 -2.4H2 M-2 0H2 M-2 2.4H2",
      front, gsw)
  elseif key:find("pdf", 1, true) or key:find("document", 1, true) or
         key:find("markdown", 1, true) or key:find("text%-x%-generic", 1, true) or
         key:find("log", 1, true) or key:find("anki", 1, true) or
         key:find("theme", 1, true) then
    glyph = stroke_path("M-4.5 -3H4.5 M-4.5 0H4.5 M-4.5 3H2.5", front, gsw)
  elseif key:find("code", 1, true) or key:find("javascript", 1, true) or
         key:find("json", 1, true) or key:find("ruby", 1, true) or
         key:find("plasma", 1, true) or key:find("html", 1, true) or
         key:find("text%-", 1, true) then
    glyph = stroke_path(
      "M-2 -3L-4.5 0L-2 3 M2 -3L4.5 0L2 3 M1 -4.2L-1 4.2", front, gsw)
  else
    glyph = stroke_path("M-4.5 -3H4.5 M-4.5 0H4.5 M-4.5 3H2.5", front, gsw)
  end
  glyph = '<g transform="translate(24 24)">\n' .. glyph .. '</g>\n'
  return string.format([[<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
  <path d="M10 5H29L38 14V43H10Z" fill="none" stroke="%s" stroke-width="2.0" stroke-linecap="butt" stroke-linejoin="miter"/>
  <path d="M29 5V14H38" fill="none" stroke="%s" stroke-width="2.0" stroke-linecap="butt" stroke-linejoin="miter"/>
%s</svg>
]], back, back, glyph)
end

function M.place_svg(name, mode, size)
  local tones = M.TONES[mode] or M.TONES.dark
  local back, front, detail = tones[2], tones[1], tones[3]
  local key = tostring(name or ""):gsub("%.svg$", ""):lower()
  local sw = size <= 16 and 2.6 or 2.0
  local glyph
  if key:find("home", 1, true) then
    glyph = stroke_path("M11 22L24 11L37 22V39H11Z M21 39V29H27V39", back, sw)
  elseif key:find("desktop", 1, true) then
    glyph = stroke_path("M10 13H38V32H10Z M24 32V39 M16 39H32", back, sw) ..
      stroke_path("M14 16H34", front, sw)
  elseif key:find("trash", 1, true) then
    glyph = stroke_path("M14 16H34 M19 16V12H29V16 M16 16L18 40H30L32 16", back, sw) ..
      stroke_path("M21 22V34 M27 22V34" .. (key:find("full", 1, true) and " M24 22V34" or ""), front, sw)
  elseif key:find("mail", 1, true) or key:find("message", 1, true) then
    glyph = stroke_path("M9 16H39V35H9Z M10 17L24 27L38 17", back, sw) ..
      stroke_path("M18 21H30", front, sw)
  elseif key:find("copy", 1, true) then
    glyph = stroke_path("M15 15H34V35H15Z M10 20V40H29", back, sw) ..
      stroke_path("M19 20H39V40H19Z", front, sw)
  elseif key:find("network", 1, true) or key:find("server", 1, true) or
         key:find("globe", 1, true) or key:find("workgroup", 1, true) then
    glyph = stroke_path("M12 14H36V34H12Z M18 34V40 M30 34V40 M12 24H36", back, sw) ..
      stroke_path("M19 19H29 M19 29H29", front, sw)
  elseif key:find("start%-here", 1, true) then
    glyph = stroke_path("M24 10L29 21L40 23L32 31L34 41L24 35L14 41L16 31L8 23L19 21Z", back, sw) ..
      stroke_path("M24 17L27 25L24 33L21 25Z", front, sw)
  else
    glyph = stroke_path("M10 5H29L38 14V43H10Z M29 5V14H38", back, sw) ..
      stroke_path("M16 22H32 M16 27H32 M16 32H27", front, sw)
  end
  return string.format([[<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 48 48">
%s</svg>
]], size, size, glyph)
end

local function custom_file_icons(dest, mode, log)
  local count = 0
  local function replace_dir(rel, accepts, generator)
    local dir = dest .. "/" .. rel
    local p = io.popen("find " .. U.shell_quote(dir) ..
      " -maxdepth 1 -type f -name '*.svg' -print 2>/dev/null")
    if not p then return end
    local files = {}
    for path in p:lines() do files[#files + 1] = path end
    p:close()
    table.sort(files)
    for _, path in ipairs(files) do
      local name = path:match("([^/]+)$")
      if not accepts or accepts(name) then
        U.write(path, generator(name))
        count = count + 1
      end
    end
  end
  replace_dir("mimetypes/scalable", nil, function(name)
    return M.mimetype_svg(name, mode)
  end)
  for _, sub in ipairs({ "places/16", "places/48" }) do
    local size = sub == "places/16" and 16 or 48
    replace_dir(sub, function(name)
      return not name:match("^folder")
    end, function(name)
      return M.place_svg(name, mode, size)
    end)
  end
  log(string.format("custom file/place icons (%s): %d", mode, count))
  return count
end

local function adjust_icon_weights(dest, log)
  local script = S.ROOT .. "/lib/signal/icon_weight_adjust.lua"
  if not U.exists(script) or not U.which("lua5.3") then return end
  local ok, _, out = U.run("env LUA_PATH=" .. U.shell_quote(
    S.ROOT .. "/lib/?.lua;" .. S.ROOT .. "/lib/?/init.lua;;") ..
    " lua5.3 " .. U.shell_quote(script) .. " " .. U.shell_quote(dest),
    { log = "/dev/null" })
  if ok then
    local line = U.trim(out or "")
    if line ~= "" and log then log(line) end
  elseif log then
    log("warning: adaptive icon weight pass skipped: " .. tostring(out or ""))
  end
end

local function custom_folders(dest, mode, log)
  local count = 0
  for _, sub in ipairs({ "places/16", "places/48" }) do
    local dir = dest .. "/" .. sub
    local p = io.popen("find " .. U.shell_quote(dir) ..
      " -maxdepth 1 \\( -type f -o -type l \\) -name 'folder*.svg' -print 2>/dev/null")
    if p then
      local files = {}
      for path in p:lines() do files[#files + 1] = path end
      p:close()
      local size = sub == "places/16" and 16 or 48
      for _, path in ipairs(files) do
        local name = path:match("([^/]+)$")
        os.remove(path)
        U.write(path, M.folder_svg(name, mode, size))
        count = count + 1
      end
    end
  end
  log(string.format("custom squarer %s folders: %d", mode, count))
  return count
end

local function write_index(dest, mode, log)
  local name = M.NAMES[mode]
  local index = U.read(dest .. "/index.theme") or
    "[Icon Theme]\nDirectories=places/16,places/48,apps/scalable,devices/scalable,preferences/scalable,mimetypes/scalable,status/scalable\n"
  index = index:gsub("Name=[^\n]*", "Name=" .. name, 1)
  local comment = mode == "dark"
    and "Muted dark synthwave/retrowave lo-fi icon theme derived from Candy"
    or "Muted dusty synthwave/retrowave lo-fi icon theme derived from Candy"
  index = index:gsub("Comment=[^\n]*", "Comment=" .. comment, 1)
  index = index:gsub("FollowsColorScheme=true", "FollowsColorScheme=false", 1)
  U.write(dest .. "/index.theme", index)
end

local function build_variant(mode, src, log, dry_run)
  local name = M.NAMES[mode]
  local dest = S.HOME .. "/.local/share/icons/" .. name
  local version = M.version()
  local marker = U.trim(U.read(dest .. "/.signal-version") or "")
  if marker == version and U.exists(dest .. "/index.theme") then
    log(name .. ": already built (" .. version .. ")")
    return true
  end
  if dry_run then
    log("would build " .. name .. " from Candy (" .. version .. ")")
    return true
  end
  if not U.exists(src .. "/index.theme") then
    return false, "Candy icons are not installed; cannot build " .. name
  end
  U.rm(dest)
  local ok, _, out = U.run("cp -a " .. U.shell_quote(src) .. " " .. U.shell_quote(dest),
    { log = "/dev/null" })
  if not ok then
    return false, "could not copy Candy for " .. name .. ": " .. U.truncate(out or "", 200)
  end
  local style = STYLES[mode]
  local p = io.popen("find " .. U.shell_quote(dest) ..
    " -type f -name '*.svg' -print0 2>/dev/null")
  local count = 0
  if p then
    local data = p:read("*a") or ""
    p:close()
    local pos = 1
    while pos <= #data do
      local z = data:find("\0", pos, true)
      local path
      if z then path = data:sub(pos, z - 1); pos = z + 1
      else path = data:sub(pos); pos = #data + 1 end
      if path ~= "" then
        local text = U.read(path)
        if text then
          U.write(path, M.sharpen_svg(normalize_tones(transform_svg(text, style), mode)))
          count = count + 1
        end
      end
    end
  end
  local okfold = custom_folders(dest, mode, log)
  custom_file_icons(dest, mode, log)
  adjust_icon_weights(dest, log)
  local aliases = M.apply_aliases(dest, nil, log)
  write_index(dest, mode, log)
  os.remove(dest .. "/preview")
  local p2 = io.popen("rm -rf " .. U.shell_quote(dest .. "/preview") .. " 2>/dev/null")
  if p2 then p2:close() end
  U.run("gtk-update-icon-cache -q " .. U.shell_quote(dest) ..
    " >/dev/null 2>&1 || true", { log = "/dev/null" })
  U.write(dest .. "/.signal-version", version .. "\n")
  log(string.format("built %s (%d SVGs graded, %d folders squared, %d app aliases)",
    name, count, okfold, aliases))
  return true
end

-- Restyle an already generated Signal base theme in place (used for the
-- packaged bundle and existing installs without needing the raw Candy tree).
function M.restyle_installed(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local changed = 0
  for _, mode in ipairs({ "dark", "light" }) do
    local dest = S.HOME .. "/.local/share/icons/" .. M.NAMES[mode]
    if U.exists(dest .. "/index.theme") then
      local marker = U.trim(U.read(dest .. "/.signal-version") or "")
      if marker ~= M.VERSION then
        if dry_run then
          log("would restyle " .. M.NAMES[mode] .. " -> " .. M.VERSION)
        else
          local marker_n = tonumber(marker)
          -- Versions 41+ add/update the fixed tray themes; the base SVG
          -- artwork is unchanged from version 40. Older versions still need
          -- restyling.
          local tray_only = marker_n == 40 or marker_n == 41
          if not tray_only then
            if not marker_n or marker_n < 27 then
              local p = io.popen("find " .. U.shell_quote(dest) ..
                " -type f -name '*.svg' -print0 2>/dev/null")
              if p then
                local data = p:read("*a") or ""
                p:close()
                local pos = 1
                while pos <= #data do
                  local z = data:find("\0", pos, true)
                  local path
                  if z then path = data:sub(pos, z - 1); pos = z + 1
                  else path = data:sub(pos); pos = #data + 1 end
                  if path ~= "" then
                    local text = U.read(path)
                    if text then
                      local stroke = has_visible_stroke(text)
                      local next_text
                      if marker == "21" then
                        next_text = stroke and M.normalize_stroke_widths(text, 2.1)
                          or M.add_edge_filter(text)
                      elseif marker == "22" then
                        if stroke then
                          next_text = M.normalize_stroke_widths(
                            M.remove_edge_filter(text), 2.1)
                        else
                          next_text = text:gsub(
                            '(<filter id="signal%-edge".-radius=")[%d%.]+(")',
                            "%10.24%2")
                        end
                      elseif marker == "23" or marker == "24" or
                             marker == "25" or marker == "26" then
                        if stroke then
                          next_text = M.normalize_stroke_widths(text, 2.1)
                        else
                          next_text = text:gsub(
                            '(<filter id="signal%-edge".-radius=")[%d%.]+(")',
                            "%10.24%2")
                          if not next_text:find('id="signal-edge"', 1, true) then
                            next_text = M.add_edge_filter(next_text)
                          end
                        end
                      else
                        next_text = M.sharpen_svg(text)
                      end
                      U.write(path, next_text)
                      changed = changed + 1
                    end
                  end
                end
              end
            end
            custom_folders(dest, mode, function() end)
            custom_file_icons(dest, mode, function() end)
            adjust_icon_weights(dest, log)
          end
          U.write(dest .. "/.signal-version", M.VERSION .. "\n")
          if not tray_only then
            U.run("gtk-update-icon-cache -q " .. U.shell_quote(dest) ..
              " >/dev/null 2>&1 || true", { log = "/dev/null" })
          end
          log("restyled " .. M.NAMES[mode] .. " -> " .. M.VERSION)
        end
      end
    end
  end
  if changed > 0 then log("sharpened " .. changed .. " SVGs") end
  if U.exists(S.HOME .. "/.local/share/icons/" .. M.NAMES.dark .. "/index.theme") and
     U.exists(S.HOME .. "/.local/share/icons/" .. M.NAMES.light .. "/index.theme") then
    local ok_tray, tray_err = M.build_tray_variants(log, opts)
    if not ok_tray then return false, tray_err end
  end
  return true
end

function M.build(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local src = S.HOME .. "/.local/share/icons/candy-icons"
  local ok, err = build_variant("dark", src, log, dry_run)
  if not ok then return false, err end
  ok, err = build_variant("light", src, log, dry_run)
  if not ok then return false, err end
  ok, err = M.build_tray_variants(log, opts)
  if not ok then return false, err end
  return true
end

local function sha256_of(path)
  local p = io.popen("sha256sum " .. U.shell_quote(path) .. " 2>/dev/null")
  if not p then return nil end
  local line = p:read("*l")
  p:close()
  return line and line:match("^([0-9a-fA-F]+)") or nil
end

-- Install the checked-in packaged copy of the Signal theme when present,
-- falling back to building from Candy when no bundle exists. Returns nil when
-- no bundle is available so callers can use the fallback.
function M.install_bundle(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local archive = M.bundle_path()
  if not U.exists(archive) then return nil end
  local version = M.version()
  local base = S.HOME .. "/.local/share/icons"
  local required = {
    M.NAMES.dark, M.NAMES.light, M.TRAY_NAMES.dark, M.TRAY_NAMES.light,
  }
  local current = true
  for _, name in ipairs(required) do
    local dest = base .. "/" .. name
    if U.trim(U.read(dest .. "/.signal-version") or "") ~= version or
       not U.exists(dest .. "/index.theme") then
      current = false
    end
  end
  if current then
    log("Signal icon theme: already installed (bundled " .. version .. ")")
    return true
  end
  if dry_run then
    log("would install bundled Signal icon theme (" .. version .. ") → " .. base)
    return true
  end
  local sha_path = archive .. ".sha256"
  if U.exists(sha_path) then
    local expected = (U.read(sha_path) or ""):match("^%s*([0-9a-fA-F]+)")
    if expected and sha256_of(archive) ~= expected:lower() then
      return false, "bundled Signal icon theme checksum mismatch: " .. archive
    end
  end
  U.mkdir(base)
  local tmp = base .. "/.signal-bundle-" .. tostring(os.time()) .. "-" ..
    tostring(math.random(100000))
  U.rm(tmp)
  U.mkdir(tmp)
  local ok, _, out = U.run("tar -xzf " .. U.shell_quote(archive) ..
    " -C " .. U.shell_quote(tmp), { log = "/dev/null" })
  if not ok then
    U.rm(tmp)
    return false, "could not extract bundled Signal icon theme: " ..
      U.truncate(out or "", 200)
  end
  for _, name in ipairs(required) do
    local src = tmp .. "/" .. name
    local dest = base .. "/" .. name
    if not U.exists(src .. "/index.theme") then
      U.rm(tmp)
      return false, "bundled Signal icon theme is missing " .. name
    end
    U.rm(dest)
    local ok2, _, out2 = U.run("mv " .. U.shell_quote(src) .. " " ..
      U.shell_quote(dest), { log = "/dev/null" })
    if not ok2 then
      U.rm(tmp)
      return false, "could not install bundled " .. name .. ": " ..
        U.truncate(out2 or "", 200)
    end
  end
  U.rm(tmp)
  for _, name in ipairs(required) do
    local dest = base .. "/" .. name
    U.run("gtk-update-icon-cache -q " .. U.shell_quote(dest) ..
      " >/dev/null 2>&1 || true", { log = "/dev/null" })
  end
  log("installed bundled Signal icon theme (" .. version .. ") → " .. base)
  return true
end

-- Package the built Signal base and tray icon themes into assets/icon-themes/.
function M.package(log, opts)
  opts = opts or {}
  log = log or function() end
  local dry_run = opts.dry_run == true
  local base = S.HOME .. "/.local/share/icons"
  local required = {
    M.NAMES.dark, M.NAMES.light, M.TRAY_NAMES.dark, M.TRAY_NAMES.light,
  }
  local have_base = U.exists(base .. "/" .. M.NAMES.dark .. "/index.theme") and
    U.exists(base .. "/" .. M.NAMES.light .. "/index.theme")
  local ok, err
  if have_base then
    ok, err = M.restyle_installed(log, opts)
  else
    ok, err = M.build(log, opts)
  end
  if not ok then return false, err end
  local archive = opts.out or M.bundle_path()
  if dry_run then
    log("would package " .. M.version() .. " → " .. archive)
    return true
  end
  for _, name in ipairs(required) do
    local dest = base .. "/" .. name
    if not U.exists(dest .. "/index.theme") then
      return false, "cannot package: missing " .. dest .. "/index.theme"
    end
  end
  U.mkdir(archive:match("^(.*)/[^/]+$"))
  local tmp = archive .. ".tmp." .. tostring(os.time()) .. "." ..
    tostring(math.random(100000))
  local tar_dirs = {}
  for _, name in ipairs(required) do tar_dirs[#tar_dirs + 1] = U.shell_quote(name) end
  local cmd = "tar --sort=name --mtime='UTC 2026-01-01' --owner=0 --group=0 " ..
    "--numeric-owner --exclude='icon-theme.cache' -czf " .. U.shell_quote(tmp) ..
    " -C " .. U.shell_quote(base) .. " " .. table.concat(tar_dirs, " ")
  local ok2, _, out = U.run(cmd, { log = "/dev/null" })
  if not ok2 then
    os.remove(tmp)
    return false, "could not create icon theme archive: " .. U.truncate(out or "", 200)
  end
  os.rename(tmp, archive)
  local sha = sha256_of(archive)
  if sha then
    U.write(archive .. ".sha256", sha .. "  " .. M.bundle_name() .. "\n")
  end
  log("packaged Signal icon theme (" .. M.version() .. ") → " .. archive)
  return true
end

return M
