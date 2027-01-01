-- Auto theme: derive a complete, contrast-checked palette from the wallpaper.
-- Uses ImageMagick only to decode/resample pixels; all color selection is Lua.
local S = require("signal")
local U = require("signal.util")

local M = {}

M.AUTO_FILE = S.THEME_AUTO

M.VARIANTS = { "default", "inverted", "complementary" }

function M.normalize_variant(value)
  local key = tostring(value or ""):lower():match("^%s*(.-)%s*$") or ""
  if key == "" or key == "standard" or key == "normal" then return "default" end
  if key == "complimentary" then return "complementary" end
  if key == "default" or key == "inverted" or key == "complementary" then
    return key
  end
  return "default"
end

-- Strict validation for ~/.config/signal-de/theme.conf (unknown keys are rejected rather than
-- silently falling back).
function M.validate_variant(value)
  local key = tostring(value or ""):lower():match("^%s*(.-)%s*$") or ""
  if key == "complimentary" then return "complementary" end
  if key == "" or key == "default" or key == "standard" or key == "normal" then
    return "default"
  end
  if key == "inverted" or key == "complementary" then return key end
  return nil
end

M.CORE_VARS = {
  "bg", "surface", "surface_alt", "fg", "muted", "border",
  "accent", "accent_fg", "urgent",
}
M.ANSI_VARS = {
  "ansi0", "ansi1", "ansi2", "ansi3", "ansi4", "ansi5", "ansi6", "ansi7",
  "ansi8", "ansi9", "ansi10", "ansi11", "ansi12", "ansi13", "ansi14", "ansi15",
}
M.COLOR_VARS = {}
for _, v in ipairs(M.CORE_VARS) do M.COLOR_VARS[#M.COLOR_VARS + 1] = v end
for _, v in ipairs(M.ANSI_VARS) do M.COLOR_VARS[#M.COLOR_VARS + 1] = v end

-- ---------------------------------------------------------------------------
-- Color math (sRGB <-> HSL + WCAG contrast)
-- ---------------------------------------------------------------------------

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

function M.hex_to_rgb(hex)
  hex = tostring(hex):gsub("^#", "")
  return tonumber(hex:sub(1, 2), 16) / 255,
         tonumber(hex:sub(3, 4), 16) / 255,
         tonumber(hex:sub(5, 6), 16) / 255
end

function M.rgb_to_hex(r, g, b)
  return string.format("#%02x%02x%02x",
    math.floor(clamp(r, 0, 1) * 255 + 0.5),
    math.floor(clamp(g, 0, 1) * 255 + 0.5),
    math.floor(clamp(b, 0, 1) * 255 + 0.5))
end

function M.rgb_to_hsl(r, g, b)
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

function M.hsl_to_rgb(h, s, l)
  h = (h % 360) / 360
  local function hue(p, q, t)
    if t < 0 then t = t + 1 end
    if t > 1 then t = t - 1 end
    if t < 1 / 6 then return p + (q - p) * 6 * t end
    if t < 1 / 2 then return q end
    if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
    return p
  end
  if s == 0 then return l, l, l end
  local q = l < 0.5 and l * (1 + s) or l + s - l * s
  local p = 2 * l - q
  return hue(p, q, h + 1 / 3), hue(p, q, h), hue(p, q, h - 1 / 3)
end

function M.hsl_to_hex(h, s, l)
  local r, g, b = M.hsl_to_rgb(h, clamp(s, 0, 1), clamp(l, 0, 1))
  return M.rgb_to_hex(r, g, b)
end

local function srgb_linear(c)
  if c <= 0.04045 then return c / 12.92 end
  return ((c + 0.055) / 1.055) ^ 2.4
end

function M.luminance(hex)
  local r, g, b = M.hex_to_rgb(hex)
  return 0.2126 * srgb_linear(r) + 0.7152 * srgb_linear(g) + 0.0722 * srgb_linear(b)
end

function M.contrast(a, b)
  local la, lb = M.luminance(a), M.luminance(b)
  if la < lb then la, lb = lb, la end
  return (la + 0.05) / (lb + 0.05)
end

-- Pick the closer-to-readable dark or light foreground for a bright or dark
-- accent surface. Always reaches at least 4.5:1 by falling back to pure
-- black/white when tinted options fail.
function M.accent_foreground(accent_hex, appearance)
  local dark_fg = appearance == "light" and "#1a1714" or "#141210"
  local light_fg = appearance == "light" and "#faf7f4" or "#f5f0e8"
  local chosen = M.contrast(accent_hex, dark_fg) >= M.contrast(accent_hex, light_fg)
    and dark_fg or light_fg
  if M.contrast(accent_hex, chosen) >= 4.5 then return chosen end
  return M.contrast(accent_hex, "#000000") >= M.contrast(accent_hex, "#ffffff")
    and "#000000" or "#ffffff"
end

-- Adjust lightness (then saturation if needed) until `hex` reaches `ratio`
-- contrast against `against`. Direction is "lighten" on dark backgrounds and
-- "darken" on light backgrounds.
local function ensure_contrast(h, s, l, against, ratio, direction)
  local hex = M.hsl_to_hex(h, s, l)
  if M.contrast(hex, against) >= ratio then return hex, h, s, l end
  local step = direction == "lighten" and 0.02 or -0.02
  for _ = 1, 50 do
    l = clamp(l + step, 0, 1)
    hex = M.hsl_to_hex(h, s, l)
    if M.contrast(hex, against) >= ratio then return hex, h, s, l end
  end
  local s2 = direction == "lighten" and clamp(s * 1.1 + 0.05, 0, 1) or clamp(s + 0.08, 0, 1)
  for _ = 1, 25 do
    if direction == "lighten" then l = clamp(l + 0.02, 0, 1) else l = clamp(l - 0.02, 0, 1) end
    hex = M.hsl_to_hex(h, s2, l)
    if M.contrast(hex, against) >= ratio then return hex, h, s2, l end
  end
  return hex, h, s, l
end

-- Return a colour at least `ratio` contrast against `against`. Keeps `fg` when
-- it already passes; otherwise adjusts lightness away from the background and
-- finally falls back to black or white so the guarantee always holds.
function M.readable(fg, against, ratio)
  ratio = ratio or 4.5
  if not fg or not against then return fg end
  if M.contrast(fg, against) >= ratio then return fg end
  local r, g, b = M.hex_to_rgb(fg)
  local h, s, l = M.rgb_to_hsl(r, g, b)
  local direction = M.luminance(against) < 0.5 and "lighten" or "darken"
  local hex = ensure_contrast(h, s, l, against, ratio, direction)
  if M.contrast(hex, against) >= ratio then return hex end
  return M.contrast(against, "#000000") >= M.contrast(against, "#ffffff")
    and "#000000" or "#ffffff"
end

-- ---------------------------------------------------------------------------
-- Wallpaper sampling
-- ---------------------------------------------------------------------------

local function hue_dist(a, b)
  local d = math.abs(a - b) % 360
  return d > 180 and 360 - d or d
end

local function image_tool()
  return U.which("magick") or U.which("convert")
end

local function sample_image(path, size)
  size = size or 48
  local tool = image_tool()
  if not tool then return nil, "ImageMagick (magick/convert) is not installed" end
  local cmd = tool .. " " .. U.shell_quote(path) ..
    " -auto-orient -resize " .. U.shell_quote(size .. "x" .. size .. "^") ..
    " -gravity center -extent " .. U.shell_quote(size .. "x" .. size) ..
    " -depth 8 rgb:- 2>/dev/null"
  local p = io.popen(cmd, "r")
  if not p then return nil, "cannot run " .. tool end
  local raw = p:read("*a")
  p:close()
  local expected = size * size * 3
  if not raw or #raw < expected then
    return nil, "could not decode wallpaper: " .. path
  end
  local pixels = {}
  local idx = 1
  local dark, light, total_luma, total_l, vivid = 0, 0, 0, 0, 0
  local lightness = {}
  for i = 1, size * size do
    local r, g, b = raw:byte(idx) / 255, raw:byte(idx + 1) / 255, raw:byte(idx + 2) / 255
    idx = idx + 3
    local h, s, l = M.rgb_to_hsl(r, g, b)
    if l < 0.35 then dark = dark + 1 elseif l > 0.65 then light = light + 1 end
    total_luma = total_luma + M.luminance(M.rgb_to_hex(r, g, b))
    total_l = total_l + l
    lightness[i] = l
    if s > 0.2 then vivid = vivid + 1 end
    pixels[i] = { r = r, g = g, b = b, h = h, s = s, l = l }
  end
  local n = #pixels
  table.sort(lightness)
  local median_l = n % 2 == 1 and lightness[(n + 1) // 2]
    or (lightness[n // 2] + lightness[n // 2 + 1]) / 2
  return {
    pixels = pixels,
    dark_fraction = dark / n,
    light_fraction = light / n,
    mean_luma = total_luma / n,
    mean_l = total_l / n,
    median_l = median_l,
    vivid_fraction = vivid / n,
  }, nil
end

local SEMANTIC_ANCHORS = {
  red = 6, yellow = 48, green = 140, cyan = 188, blue = 220, magenta = 305,
}
-- Deterministic order so fallback shades differ from each other.
local SEMANTIC_ORDER = { "red", "green", "yellow", "blue", "magenta", "cyan" }
local FALLBACK_OFFSETS = { 0.04, -0.02, 0.08, -0.05, 0.01, 0.05 }

-- Find dominant hue / saturation / existing hue clusters from the wallpaper.
local function analyze_samples(sample)
  local bins = {}
  for i = 0, 11 do bins[i] = { w = 0, ws = 0, wl = 0, sin = 0, cos = 0 } end
  local vivid = {}
  local vivid_count, total_w = 0, 0

  local function add_bin(bin, p, w)
    local b = bins[bin]
    b.w = b.w + w
    b.ws = b.ws + w * p.s
    b.wl = b.wl + w * p.l
    b.sin = b.sin + w * math.sin(math.rad(p.h))
    b.cos = b.cos + w * math.cos(math.rad(p.h))
  end

  for _, p in ipairs(sample.pixels) do
    if p.s >= 0.12 and p.l >= 0.08 and p.l <= 0.93 then
      local w = p.s * (0.35 + 0.65 * (1 - math.abs(p.l - 0.5) * 2))
      local bin = math.floor(p.h / 30) % 12
      add_bin(bin, p, w)
      total_w = total_w + w
    end
    if p.s >= 0.20 and p.l >= 0.18 and p.l <= 0.85 then
      vivid_count = vivid_count + 1
      local score = p.s * 1.4 + (1 - math.abs(p.l - 0.55) * 2)
      vivid[#vivid + 1] = { p = p, score = score }
    end
  end

  -- Actual hue clusters present in the wallpaper, strongest first.
  local clusters = {}
  for i = 0, 11 do
    local b = bins[i]
    if b.w > 0.05 then
      local h = math.deg(math.atan(b.sin, b.cos)) % 360
      clusters[#clusters + 1] = { h = h, s = b.ws / b.w, l = b.wl / b.w, w = b.w }
    end
  end
  table.sort(clusters, function(a, b) return a.w > b.w end)

  -- Dominant hue = strongest cluster smoothed with neighbors.
  local base_hue, base_sat, neutral = 0, 0, true
  if #clusters > 0 and total_w > 0.5 then
    local sum_sin, sum_cos, sw, ss = 0, 0, 0, 0
    for i = 0, 11 do
      local b = bins[i]
      local w = b.w
      if w > 0 then
        local rad = math.rad(i * 30 + 15)
        sum_sin = sum_sin + w * math.sin(rad)
        sum_cos = sum_cos + w * math.cos(rad)
        sw = sw + w
        ss = ss + w * (b.ws / b.w)
      end
    end
    if sw > 0 then
      base_hue = math.deg(math.atan(sum_sin, sum_cos)) % 360
      base_sat = ss / sw
      neutral = base_sat < 0.14
    end
  else
    -- Nearly grayscale wallpaper: keep the tiny real hue (if any) so tints
    -- remain derived from the wallpaper instead of invented.
    local hs, hc, hw = 0, 0, 0
    for _, p in ipairs(sample.pixels) do
      if p.s > 0.01 then
        local w = p.s
        hs = hs + w * math.sin(math.rad(p.h))
        hc = hc + w * math.cos(math.rad(p.h))
        hw = hw + w
      end
    end
    if hw > 0 then base_hue = math.deg(math.atan(hs, hc)) % 360 end
    base_sat = hw / #sample.pixels
    neutral = true
  end

  -- Accent candidate: highest scoring vivid cluster (top 10%).
  local accent = nil
  if #vivid > 0 then
    table.sort(vivid, function(a, b) return a.score > b.score end)
    local take = math.max(1, math.floor(#vivid * 0.10))
    local as, al, wsum, sin_s, cos_s = 0, 0, 0, 0, 0
    for i = 1, take do
      local p = vivid[i].p
      local w = math.max(0.05, vivid[i].score)
      sin_s = sin_s + w * math.sin(math.rad(p.h))
      cos_s = cos_s + w * math.cos(math.rad(p.h))
      as = as + w * p.s
      al = al + w * p.l
      wsum = wsum + w
    end
    accent = { h = math.deg(math.atan(sin_s, cos_s)) % 360, s = as / wsum, l = al / wsum }
  elseif #clusters > 0 then
    accent = { h = clusters[1].h, s = clusters[1].s, l = clusters[1].l }
  elseif base_sat > 0.01 then
    accent = { h = base_hue, s = base_sat, l = 0.5 }
  end

  -- Semantic colors: select actual wallpaper pixels in each hue sector.
  local semantic = {}
  for name, anchor in pairs(SEMANTIC_ANCHORS) do
    local count, wsum, ss, sl, sin_s, cos_s = 0, 0, 0, 0, 0, 0
    for _, p in ipairs(sample.pixels) do
      if p.s >= 0.16 and p.l >= 0.16 and p.l <= 0.88 and hue_dist(p.h, anchor) <= 32 then
        local w = p.s * (1 - hue_dist(p.h, anchor) / 44)
        count = count + 1
        sin_s = sin_s + w * math.sin(math.rad(p.h))
        cos_s = cos_s + w * math.cos(math.rad(p.h))
        ss = ss + w * p.s
        sl = sl + w * p.l
        wsum = wsum + w
      end
    end
    local min_count = math.max(2, math.floor(vivid_count * 0.015))
    if count >= min_count and wsum > 0.25 then
      semantic[name] = {
        h = math.deg(math.atan(sin_s, cos_s)) % 360,
        s = ss / wsum,
        l = sl / wsum,
      }
    end
  end

  return {
    base_hue = base_hue,
    base_sat = base_sat,
    neutral = neutral,
    accent = accent,
    semantic = semantic,
    clusters = clusters,
  }
end

-- ---------------------------------------------------------------------------
-- Palette generation
-- ---------------------------------------------------------------------------

-- A semantic color (red/green/...): use matching wallpaper pixels when found;
-- otherwise fall back to a shade of a hue that actually exists in the wallpaper.
-- Variants:
--   default       extracted hues (current behaviour)
--   inverted      same values with every accent/semantic hue rotated 180°
--   complementary keep the dominant wallpaper hue as the base and synthesize
--                 standard accent colours opposite it for high contrast on
--                 monochrome/one-sided wallpapers.
local function semantic_color(analysis, name, target_l, min_s, direction, against, ratio, variant, main_hue)
  local idx = 0
  for i, n in ipairs(SEMANTIC_ORDER) do if n == name then idx = i break end end
  local h, s, l = nil, nil, target_l
  if variant == "complementary" then
    -- Keep the wallpaper's main accent hue and generate two split-complementary
    -- partner hues from it; the six ANSI colours use different shades of these
    -- three hues so monochrome wallpapers still yield a varied palette.
    local base = main_hue or analysis.base_hue or 0
    local c1 = (base + 150) % 360
    local c2 = (base + 210) % 360
    local shade = 0
    if name == "red" then
      h = base
    elseif name == "yellow" then
      h = base
      shade = 0.09
    elseif name == "green" then
      h = c1
    elseif name == "cyan" then
      h = c1
      shade = 0.09
    elseif name == "blue" then
      h = c2
    else -- magenta
      h = c2
      shade = 0.09
    end
    s = clamp(0.52 + (analysis.base_sat or 0) * 0.22, 0.44, 0.74) *
      (shade > 0 and 0.92 or 1.0)
    local l_shift = direction == "darken" and shade * 0.55 or shade
    l = clamp(target_l + l_shift + ((FALLBACK_OFFSETS[idx] or 0) * 0.15), 0, 1)
  else
    local hint = analysis.semantic[name]
    if hint then
      h = hint.h
      s = hint.s < 0.12 and clamp(hint.s * 2.0, 0.05, 0.25)
        or clamp(math.max(hint.s, min_s), 0.34, 0.84)
    else
      local clusters = analysis.clusters
      local cluster = clusters[(idx > 0 and ((idx - 1) % math.max(#clusters, 1)) + 1) or 1]
      if cluster then
        h = cluster.h
        l = clamp(target_l + (FALLBACK_OFFSETS[idx] or 0), 0, 1)
        if analysis.base_sat < 0.05 then
          s = 0.0
        elseif cluster.s < 0.12 then
          s = clamp(cluster.s * 2.0 + 0.04, 0.05, 0.22)
        else
          s = clamp(math.max(cluster.s, min_s), 0.34, 0.84)
        end
      else
        -- Truly grayscale image: shades of the neutral wallpaper color.
        h = analysis.base_hue
        l = clamp(target_l + (FALLBACK_OFFSETS[idx] or 0), 0, 1)
        s = 0.0
      end
    end
    if variant == "inverted" then
      h = ((h or 0) + 180) % 360
    end
  end
  return ensure_contrast(h, s, l, against, ratio or 4.5, direction)
end

function M.derive(wallpaper_path, appearance, prepared_sample, prepared_analysis, variant)
  variant = M.normalize_variant(variant)
  if not wallpaper_path or wallpaper_path == "" then
    return nil, "no wallpaper configured"
  end
  if not U.exists(wallpaper_path) then
    return nil, "wallpaper not found: " .. wallpaper_path
  end
  local sample, err = prepared_sample or sample_image(wallpaper_path)
  if not sample then return nil, err end

  local a = prepared_analysis or analyze_samples(sample)
  -- Auto appearance uses median HSL lightness: it sits on a perceptual scale
  -- (0.5 = neutral) and is robust to a bright subject on a dark image or a
  -- dark subject on a bright one, unlike WCAG relative luminance which heavily
  -- underweights saturated darks. Below ~0.42 reads as a dark wallpaper.
  local wallpaper_is_dark = sample.median_l < 0.42
  local resolved
  if appearance == nil or appearance == "auto" then
    resolved = wallpaper_is_dark and "dark" or "light"
  elseif appearance == "light" then
    resolved = "light"
  else
    resolved = "dark"
  end
  local dark = resolved ~= "light"
  local base_hue = a.base_hue
  local pure_neutral = a.base_sat < 0.05
  local tint_s = pure_neutral and 0.0
    or (a.base_sat < 0.08 and clamp(a.base_sat * 0.8, 0.02, 0.06)
        or clamp(a.base_sat * (dark and 0.30 or 0.22), 0.07, 0.30))
  local pal = {}

  -- Accent hue/saturation from the most vivid wallpaper cluster; keep muted
  -- when the wallpaper itself is nearly neutral.
  local ah, as = base_hue, 0.20
  if a.accent then
    ah = a.accent.h
    as = a.accent.s
  end
  if a.neutral then
    if pure_neutral then
      ah, as = 0.0, 0.0
    else
      as = clamp(math.max(as * 1.15, 0.14), 0.10, 0.30)
    end
  else
    as = clamp(math.max(as * 1.10, 0.48), 0.42, 0.84)
  end

  -- Palette variants only move accent/semantic hues; backgrounds, surfaces,
  -- borders, fg and muted stay tied to the dominant wallpaper hue. Inverted
  -- flips the extracted accent hues; Complementary keeps the main accent and
  -- synthesizes two complementary partner hues for the semantic palette.
  local main_hue = ah
  if variant == "inverted" then
    ah = (ah + 180) % 360
  end

  if dark then
    pal.bg = M.hsl_to_hex(base_hue, tint_s * 0.85, 0.075)
    pal.surface = M.hsl_to_hex(base_hue, tint_s * 0.90, 0.125)
    pal.surface_alt = M.hsl_to_hex(base_hue, tint_s * 0.95, 0.18)
    pal.border = M.hsl_to_hex(base_hue, tint_s * 0.85, 0.30)
    pal.fg = ensure_contrast(base_hue, clamp(tint_s * 0.5, 0.02, 0.14), 0.90, pal.surface, 8.0, "lighten")
    pal.muted = ensure_contrast(base_hue, clamp(tint_s * 0.6, 0.03, 0.16), 0.66, pal.surface, 4.5, "lighten")

    local accent_hex = ensure_contrast(ah, as, 0.64, pal.surface, 4.5, "lighten")
    pal.accent = accent_hex
    local dark_fg = M.hsl_to_hex(base_hue, tint_s * 0.5, 0.08)
    local light_fg = M.hsl_to_hex(base_hue, clamp(tint_s * 0.3, 0.02, 0.10), 0.97)
    pal.accent_fg = M.contrast(pal.accent, dark_fg) >= M.contrast(pal.accent, light_fg)
      and dark_fg or light_fg
    if M.contrast(pal.accent, pal.accent_fg) < 4.5 then
      pal.accent_fg = M.contrast(pal.accent, "#000000") >= M.contrast(pal.accent, "#ffffff")
        and "#000000" or "#ffffff"
    end

    local function ansi_sem(name, l, min_s, ratio)
      return semantic_color(a, name, l, min_s, "lighten", pal.bg, ratio, variant, main_hue)
    end
    pal.ansi0 = ensure_contrast(base_hue, tint_s * 0.6, 0.22, pal.bg, 1.5, "lighten")
    pal.ansi8 = ensure_contrast(base_hue, tint_s * 0.5, 0.48, pal.bg, 3.1, "lighten")
    pal.ansi7 = ensure_contrast(base_hue, clamp(tint_s * 0.5, 0.02, 0.14), 0.86, pal.bg, 8.0, "lighten")
    pal.ansi15 = ensure_contrast(base_hue, clamp(tint_s * 0.3, 0.02, 0.10), 0.97, pal.bg, 10.0, "lighten")

    local base_colors = {}
    local l_targets = { red = 0.64, green = 0.67, yellow = 0.70, blue = 0.67, magenta = 0.67, cyan = 0.67 }
    for _, name in ipairs(SEMANTIC_ORDER) do
      base_colors[name] = ansi_sem(name, l_targets[name], 0.50, 4.5)
    end
    local bright_colors = {}
    for name, hex in pairs(base_colors) do
      local h2, s2, l2 = M.rgb_to_hsl(M.hex_to_rgb(hex))
      bright_colors[name] = ensure_contrast(h2, clamp(s2 * 1.05, 0.35, 0.9), clamp(l2 + 0.11, 0, 0.86),
                                            pal.bg, 4.5, "lighten")
    end
    pal.ansi1, pal.ansi2, pal.ansi3 = base_colors.red, base_colors.green, base_colors.yellow
    pal.ansi4, pal.ansi5, pal.ansi6 = base_colors.blue, base_colors.magenta, base_colors.cyan
    pal.ansi9, pal.ansi10, pal.ansi11 = bright_colors.red, bright_colors.green, bright_colors.yellow
    pal.ansi12, pal.ansi13, pal.ansi14 = bright_colors.blue, bright_colors.magenta, bright_colors.cyan

    -- Urgent uses the reddish hint if present, else a shade from the palette.
    pal.urgent = semantic_color(a, "red", 0.63, 0.62, "lighten", pal.bg, 4.5, variant, main_hue)
    if M.contrast(pal.urgent, pal.bg) < 4.5 then
      pal.urgent = ensure_contrast(ah, clamp(as + 0.1, 0, 0.85), 0.63, pal.bg, 4.5, "lighten")
    end
  else
    local light_tint = clamp(tint_s * 0.75, 0.03, 0.22)
    pal.bg = M.hsl_to_hex(base_hue, light_tint, 0.955)
    pal.surface = M.hsl_to_hex(base_hue, light_tint * 0.6, 0.985)
    pal.surface_alt = M.hsl_to_hex(base_hue, light_tint * 0.85, 0.905)
    pal.border = M.hsl_to_hex(base_hue, light_tint * 0.75, 0.77)
    pal.fg = ensure_contrast(base_hue, clamp(tint_s * 0.6, 0.03, 0.18), 0.12, pal.surface, 9.0, "darken")
    pal.muted = ensure_contrast(base_hue, clamp(tint_s * 0.5, 0.03, 0.15), 0.42, pal.surface, 4.5, "darken")

    local accent_hex = ensure_contrast(ah, as, 0.46, pal.bg, 4.5, "darken")
    pal.accent = accent_hex
    local dark_fg = M.hsl_to_hex(base_hue, tint_s * 0.5, 0.12)
    local light_fg = M.hsl_to_hex(base_hue, 0.03, 0.98)
    pal.accent_fg = M.contrast(pal.accent, dark_fg) >= M.contrast(pal.accent, light_fg)
      and dark_fg or light_fg
    if M.contrast(pal.accent, pal.accent_fg) < 4.5 then
      pal.accent_fg = M.contrast(pal.accent, "#000000") >= M.contrast(pal.accent, "#ffffff")
        and "#000000" or "#ffffff"
    end

    local function ansi_sem(name, l, min_s, ratio)
      return semantic_color(a, name, l, min_s, "darken", pal.bg, ratio, variant, main_hue)
    end
    pal.ansi0 = ensure_contrast(base_hue, clamp(tint_s * 0.5, 0.02, 0.15), 0.20, pal.bg, 8.0, "darken")
    pal.ansi8 = ensure_contrast(base_hue, clamp(tint_s * 0.4, 0.02, 0.12), 0.48, pal.bg, 4.5, "darken")
    pal.ansi7 = ensure_contrast(base_hue, clamp(tint_s * 0.5, 0.02, 0.12), 0.68, pal.bg, 2.5, "darken")
    pal.ansi15 = ensure_contrast(base_hue, clamp(tint_s * 0.3, 0.02, 0.10), 0.83, pal.bg, 1.4, "darken")

    local base_colors = {}
    local l_targets = { red = 0.44, green = 0.42, yellow = 0.42, blue = 0.44, magenta = 0.44, cyan = 0.42 }
    for _, name in ipairs(SEMANTIC_ORDER) do
      base_colors[name] = ansi_sem(name, l_targets[name], 0.52, 4.5)
    end
    local bright_colors = {}
    for name, hex in pairs(base_colors) do
      local h2, s2, l2 = M.rgb_to_hsl(M.hex_to_rgb(hex))
      bright_colors[name] = ensure_contrast(h2, clamp(s2 * 1.05, 0.35, 0.9), clamp(l2 + 0.10, 0, 0.62),
                                            pal.bg, 4.5, "darken")
    end
    pal.ansi1, pal.ansi2, pal.ansi3 = base_colors.red, base_colors.green, base_colors.yellow
    pal.ansi4, pal.ansi5, pal.ansi6 = base_colors.blue, base_colors.magenta, base_colors.cyan
    pal.ansi9, pal.ansi10, pal.ansi11 = bright_colors.red, bright_colors.green, bright_colors.yellow
    pal.ansi12, pal.ansi13, pal.ansi14 = bright_colors.blue, bright_colors.magenta, bright_colors.cyan

    pal.urgent = semantic_color(a, "red", 0.45, 0.62, "darken", pal.bg, 4.5, variant, main_hue)
    if M.contrast(pal.urgent, pal.bg) < 4.5 then
      pal.urgent = ensure_contrast(ah, clamp(as + 0.1, 0, 0.85), 0.45, pal.bg, 4.5, "darken")
    end
  end

  -- Guarantee the generated palette satisfies every audited WCAG pair.
  local direction = dark and "lighten" or "darken"
  local function repair(field, against, ratio)
    if not pal[field] or M.contrast(pal[field], against) >= ratio then return end
    local r, g, b = M.hex_to_rgb(pal[field])
    local h, s, l = M.rgb_to_hsl(r, g, b)
    pal[field] = ensure_contrast(h, s, l, against, ratio, direction)
  end
  repair("fg", pal.bg, 4.5)
  repair("fg", pal.surface, 7.0)
  repair("fg", pal.surface_alt, 7.0)
  repair("muted", pal.bg, 4.5)
  repair("muted", pal.surface, 4.5)
  repair("muted", pal.surface_alt, 4.5)
  repair("accent", pal.bg, 4.5)
  repair("accent", pal.surface, 4.5)
  repair("accent", pal.surface_alt, 4.5)
  local dark_fg = M.hsl_to_hex(base_hue, clamp(tint_s * 0.5, 0.02, 0.10), dark and 0.08 or 0.12)
  local light_fg = dark
    and M.hsl_to_hex(base_hue, clamp(tint_s * 0.3, 0.02, 0.10), 0.97)
    or M.hsl_to_hex(base_hue, 0.03, 0.98)
  local best_fg = M.contrast(pal.accent, dark_fg) >= M.contrast(pal.accent, light_fg)
    and dark_fg or light_fg
  if M.contrast(pal.accent, best_fg) < 4.5 then
    best_fg = M.contrast(pal.accent, "#000000") >= M.contrast(pal.accent, "#ffffff")
      and "#000000" or "#ffffff"
  end
  pal.accent_fg = best_fg
  repair("urgent", pal.bg, 4.5)
  repair("urgent", pal.surface, 4.5)
  repair("urgent", pal.surface_alt, 4.5)
  for i = 1, 6 do
    repair("ansi" .. i, pal.bg, 4.5)
    repair("ansi" .. i, pal.surface, 4.5)
    repair("ansi" .. i, pal.surface_alt, 4.5)
  end
  repair("ansi8", pal.bg, 4.5)
  repair("ansi8", pal.surface, 4.5)
  repair("ansi8", pal.surface_alt, 4.5)

  pal.appearance = resolved
  pal.variant = variant
  pal.meta = {
    wallpaper_is_dark = wallpaper_is_dark,
    mean_luma = sample.mean_luma,
    median_l = sample.median_l,
    dominant_hue = base_hue,
    variant = variant,
    neutral_wallpaper = a.neutral,
    semantic_found = (function()
      local names = {}
      for _, n in ipairs(SEMANTIC_ORDER) do if a.semantic[n] then names[#names + 1] = n end end
      return names
    end)(),
  }
  return pal
end

-- ---------------------------------------------------------------------------
-- Persistence / freshness
-- ---------------------------------------------------------------------------

local function read_conf_lines(path)
  local text = U.read(path)
  local t = {}
  if not text then return t end
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if k then t[k] = v end
  end
  return t
end

local function mtime(path)
  local ok, _, out = U.run("stat -c %Y " .. U.shell_quote(path) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if not ok then return nil end
  return tonumber((out or ""):match("%d+")) or nil
end

function M.read_auto()
  return read_conf_lines(M.AUTO_FILE)
end

-- Per-wallpaper cache keyed by the SHA-1 of the image bytes. Everything
-- derived from a wallpaper (both dark and light palettes) lives under
-- ~/.cache/signal-de/wallpapers/<sha1>/ so switching back to an added wallpaper
-- does not rescan pixels with ImageMagick.
M.CACHE_VERSION = 5

local function palette_file(mode, variant)
  return "palette-" .. mode .. "-" .. M.normalize_variant(variant) .. ".conf"
end

local function cache_target(wallpaper)
  local wp = require("signal.wallpapers")
  local src = require("signal.wallpaper").expand(wallpaper)
  if not src or not U.exists(src) then return nil end
  local sha = wp.sha1(src)
  if not sha then return nil end
  local dir = wp.cache_dir_for_sha(sha)
  if not dir then return nil end
  return dir, sha, src
end

local function write_cache_file(path, lines)
  U.mkdir(path:match("^(.*)/[^/]+$"))
  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(100000))
  local ok, err = U.write(tmp, table.concat(lines, "\n") .. "\n")
  if not ok then return nil, err end
  os.rename(tmp, path)
  return true
end

local function palette_lines(pal, sha)
  local lines = {
    "# Generated by signal-de-autotheme. Palette cache keyed by wallpaper SHA-1.",
    "version=" .. tostring(M.CACHE_VERSION),
    "sha1=" .. tostring(sha or ""),
    "appearance=" .. tostring(pal.appearance or ""),
    "variant=" .. tostring(pal.variant or "default"),
  }
  for _, key in ipairs(M.COLOR_VARS) do
    lines[#lines + 1] = key .. "=" .. pal[key]
  end
  local meta = pal.meta or {}
  lines[#lines + 1] = "wallpaper_is_dark=" .. (meta.wallpaper_is_dark and "1" or "0")
  lines[#lines + 1] = "neutral_wallpaper=" .. (meta.neutral_wallpaper and "1" or "0")
  lines[#lines + 1] = string.format("mean_luma=%.6f", meta.mean_luma or 0)
  lines[#lines + 1] = string.format("dominant_hue=%.6f", meta.dominant_hue or 0)
  return lines
end

local function read_cached_palette(wallpaper, requested, variant)
  variant = M.normalize_variant(variant)
  local dir, sha = cache_target(wallpaper)
  if not dir then return nil end
  local meta = read_conf_lines(dir .. "/meta.conf")
  if meta.version ~= tostring(M.CACHE_VERSION) then return nil end
  local resolved = requested
  if resolved == nil or resolved == "auto" or resolved == "" then
    resolved = meta.wallpaper_is_dark == "0" and "light" or "dark"
  elseif resolved ~= "light" then
    resolved = "dark"
  end
  local raw = read_conf_lines(dir .. "/" .. palette_file(resolved, variant))
  if raw.version ~= tostring(M.CACHE_VERSION) or not raw.bg or
     (raw.variant and raw.variant ~= variant) then
    return nil
  end
  local pal = {
    appearance = resolved,
    variant = variant,
    meta = {
      wallpaper_is_dark = meta.wallpaper_is_dark ~= "0",
      neutral_wallpaper = meta.neutral_wallpaper ~= "0",
      mean_luma = tonumber(meta.mean_luma) or 0,
      median_l = tonumber(meta.median_l) or 0,
      dominant_hue = tonumber(meta.dominant_hue) or 0,
      variant = variant,
    },
  }
  for _, key in ipairs(M.COLOR_VARS) do
    if not raw[key] then return nil end
    pal[key] = raw[key]
  end
  pal.meta.sha1 = sha
  return pal
end

local function prepare_cache_complete(dir)
  local meta = read_conf_lines(dir .. "/meta.conf")
  if meta.version ~= tostring(M.CACHE_VERSION) then return false end
  for _, mode in ipairs({ "dark", "light" }) do
    for _, variant in ipairs(M.VARIANTS) do
      local raw = read_conf_lines(dir .. "/" .. palette_file(mode, variant))
      if raw.version ~= tostring(M.CACHE_VERSION) or raw.variant ~= variant or
         not raw.bg then
        return false
      end
      for _, key in ipairs(M.COLOR_VARS) do
        if not raw[key] then return false end
      end
    end
  end
  return true
end

-- Generate (or reuse) the cached dark + light palettes for all variants in one
-- ImageMagick sample pass. Called when a wallpaper is added, not on switch.
function M.prepare(wallpaper_path)
  local src = require("signal.wallpaper").expand(wallpaper_path)
  if not src or not U.exists(src) then return nil, "wallpaper not found" end
  local dir, sha = cache_target(src)
  if not dir then return nil, "could not hash wallpaper" end
  if prepare_cache_complete(dir) then return dir, sha end
  local sample, err = sample_image(src)
  if not sample then return nil, err end
  local analysis = analyze_samples(sample)
  local pals = {}
  for _, mode in ipairs({ "dark", "light" }) do
    for _, variant in ipairs(M.VARIANTS) do
      local pal = M.derive(src, mode, sample, analysis, variant)
      if not pal then return nil, "could not derive palettes" end
      pals[#pals + 1] = { mode = mode, variant = variant, pal = pal }
    end
  end
  U.mkdir(dir)
  for _, item in ipairs(pals) do
    local okw, werr = write_cache_file(dir .. "/" .. palette_file(item.mode, item.variant),
      palette_lines(item.pal, sha))
    if not okw then return nil, werr end
  end
  local first = pals[1].pal
  local meta_lines = {
    "# Generated by signal-de-autotheme. Wallpaper metadata cache.",
    "version=" .. tostring(M.CACHE_VERSION),
    "sha1=" .. tostring(sha),
    "wallpaper_is_dark=" .. (first.meta.wallpaper_is_dark and "1" or "0"),
    "neutral_wallpaper=" .. (first.meta.neutral_wallpaper and "1" or "0"),
    string.format("mean_luma=%.6f", first.meta.mean_luma or 0),
    string.format("median_l=%.6f", first.meta.median_l or 0),
    string.format("dominant_hue=%.6f", first.meta.dominant_hue or 0),
  }
  local okm, merr = write_cache_file(dir .. "/meta.conf", meta_lines)
  if not okm then return nil, merr end
  return dir, sha
end

M._read_cached_palette = read_cached_palette

function M.is_fresh(raw)
  local auto = M.read_auto()
  if not auto or not auto.bg then return false end
  if auto.cache_version ~= tostring(M.CACHE_VERSION) then return false end
  local wallpaper = require("signal.wallpaper").expand(raw.wallpaper)
  if not wallpaper or not U.exists(wallpaper) then return false end
  local requested = raw.appearance or "auto"
  if (auto.appearance_mode or auto.appearance) ~= requested then return false end
  if M.normalize_variant(auto.palette_variant or "default") ~=
     M.normalize_variant(raw.palette_variant) then
    return false
  end
  if require("signal.wallpaper").expand(auto.wallpaper) ~= wallpaper then return false end
  for _, key in ipairs(M.COLOR_VARS) do
    if not auto[key] then return false end
  end
  local WP = require("signal.wallpapers")
  local st = WP.stat(wallpaper)
  if st and auto.wallpaper_mtime and auto.wallpaper_size and
     tostring(st.mtime) == auto.wallpaper_mtime and
     tostring(st.size) == auto.wallpaper_size then
    return true
  end
  local sha = WP.sha1(wallpaper)
  if sha and auto.wallpaper_sha1 and auto.wallpaper_sha1 ~= sha then return false end
  if not (sha and auto.wallpaper_sha1 == sha) then
    local auto_mt, img_mt = mtime(M.AUTO_FILE), mtime(wallpaper)
    if auto_mt and img_mt and img_mt > auto_mt then return false end
  end
  return true
end

-- Returns the cached palette for a wallpaper if available, else derives it on
-- demand (and caches all modes/variants for next time).
function M.palette(wallpaper, requested, variant)
  variant = M.normalize_variant(variant)
  local src = require("signal.wallpaper").expand(wallpaper)
  if not src then return nil, "no wallpaper configured" end
  local pal = read_cached_palette(src, requested, variant)
  if pal then return pal end
  local okp = M.prepare(src)
  if okp then
    pal = read_cached_palette(src, requested, variant)
    if pal then return pal end
  end
  return M.derive(src, requested or "auto", nil, nil, variant)
end

function M.generate(raw, log)
  local requested = raw.appearance or "auto"
  local variant = M.normalize_variant(raw.palette_variant)
  local wallpaper = require("signal.wallpaper").expand(raw.wallpaper)
  local pal, err = M.palette(wallpaper, requested, variant)
  if not pal then return nil, err end
  local appearance = pal.appearance or (requested == "light" and "light" or "dark")
  local WP = require("signal.wallpapers")
  local sha = WP.sha1(wallpaper)
  local st = WP.stat(wallpaper)
  local meta = pal.meta or {}

  local lines = {
    "# Generated by signal-de-autotheme from the wallpaper. Do not edit by hand.",
    "name=auto",
    "cache_version=" .. tostring(M.CACHE_VERSION),
    "appearance=" .. appearance,
    "appearance_mode=" .. requested,
    "palette_variant=" .. variant,
    "wallpaper=" .. tostring(raw.wallpaper or ""),
    "wallpaper_sha1=" .. tostring(sha or ""),
    "wallpaper_mtime=" .. tostring(st and st.mtime or ""),
    "wallpaper_size=" .. tostring(st and st.size or ""),
  }
  for _, key in ipairs(M.COLOR_VARS) do
    lines[#lines + 1] = key .. "=" .. pal[key]
  end
  lines[#lines + 1] = ""
  U.mkdir(S.USER_CONFIG)
  local ok, werr = U.write(M.AUTO_FILE, table.concat(lines, "\n"))
  if not ok then return nil, werr end
  if log then
    log("auto theme " .. (sha and "loaded from cache" or "derived") ..
        " for " .. tostring(wallpaper) ..
        " (" .. appearance .. " mode" ..
        (requested == "auto" and ", mode auto from wallpaper brightness" or "") ..
        (meta.wallpaper_is_dark and ", dark wallpaper" or ", light wallpaper") ..
        (meta.neutral_wallpaper and ", neutral" or "") ..
        (variant ~= "default" and (", " .. variant .. " palette") or "") .. ")")
  end
  return pal
end

function M.ensure(raw, log)
  if M.is_fresh(raw) then
    return M.read_auto()
  end
  local pal, err = M.generate(raw, log)
  if not pal then return nil, err end
  return pal
end

-- Contrast report used by diagnostics and tests.
function M.audit(pal)
  local out = {}
  local function row(label, fg, bg, ratio)
    out[#out + 1] = {
      label = label, fg = fg, bg = bg,
      ratio = M.contrast(fg, bg), required = ratio,
      ok = M.contrast(fg, bg) >= ratio,
    }
  end
  local function surface_rows(label, field, ratio)
    row(label .. " on bg", pal[field], pal.bg, ratio)
    row(label .. " on surface", pal[field], pal.surface, ratio)
    row(label .. " on surface_alt", pal[field], pal.surface_alt, ratio)
  end
  surface_rows("fg", "fg", 4.5)
  surface_rows("muted", "muted", 4.5)
  surface_rows("accent", "accent", 4.5)
  surface_rows("urgent", "urgent", 4.5)
  surface_rows("ansi8", "ansi8", 4.5)
  row("accent_fg on accent", pal.accent_fg, pal.accent, 4.5)
  for i = 1, 6 do surface_rows("ansi" .. i, "ansi" .. i, 4.5) end
  return out
end

return M
