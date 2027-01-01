-- Generate the active Manuscript palette and GtkSourceView style scheme from
-- Signal's theme colours. Both dark and light variants are emitted so the app
-- can switch appearance live without re-rendering the theme.
local Auto = require("signal.autotheme")

local M = {}

local ROLE_KEYS = {
  "bg", "surface", "surface_alt", "fg", "muted", "border",
  "accent", "accent_fg", "urgent",
  "ansi0", "ansi1", "ansi2", "ansi3", "ansi4", "ansi5", "ansi6", "ansi7",
  "ansi8", "ansi9", "ansi10", "ansi11", "ansi12", "ansi13", "ansi14", "ansi15",
  "h1", "h2", "h3", "h4", "h5", "h6",
  "inline_code_fg", "inline_code_bg", "quote_fg", "quote_bg",
  "callout_note_bg", "callout_tip_bg", "callout_warning_bg",
  "callout_danger_bg", "callout_important_bg",
  "code_bg", "code_fg", "table_bg",
  "link", "wikilink", "footnote",
  "search_match_bg", "search_match_fg", "search_current_bg",
  "search_current_fg", "replace_flash_bg",
}
M.ROLE_KEYS = ROLE_KEYS

local function mix(a, b, t)
  local ar, ag, ab = Auto.hex_to_rgb(a)
  local br, bg, bb = Auto.hex_to_rgb(b)
  return Auto.rgb_to_hex(ar + (br - ar) * t, ag + (bg - ag) * t, ab + (bb - ab) * t)
end

local function readable(fg, bg, ratio)
  return Auto.readable(fg, bg, ratio or 4.5)
end

local function readable_against_all(fg, backgrounds, ratio)
  local out = fg
  for _, bg in ipairs(backgrounds) do out = readable(out, bg, ratio) end
  return out
end

-- Blend `color` into `surface`, reducing the tint until every text colour
-- stays readable on the resulting background.
local function tinted_bg(surface, color, max_tint, texts, ratio)
  local factor = max_tint
  while factor >= 0 do
    local out = mix(surface, color, factor)
    local ok = true
    for _, fg in ipairs(texts) do
      if Auto.contrast(fg, out) < ratio then ok = false; break end
    end
    if ok then return out end
    factor = factor - 0.02
  end
  return surface
end

function M.roles(p)
  local r = {}
  for _, key in ipairs(ROLE_KEYS) do r[key] = p[key] end
  local bg = p.bg or "#161210"
  local surface = p.surface or "#251d1b"
  local surface_alt = p.surface_alt or "#362a26"
  local appearance = p.appearance
    or (Auto.luminance(bg) > 0.5 and "light" or "dark")
  local base_bgs = { bg, surface, surface_alt }

  -- Repair text roles against every surface before building derived roles.
  local fg = readable_against_all(p.fg or "#e8e4e3", base_bgs, 4.5)
  local muted = readable_against_all(p.muted or "#b2a49f", base_bgs, 4.5)
  local accent = readable_against_all(p.accent or "#f05a56", base_bgs, 4.5)
  local urgent = readable_against_all(p.urgent or accent, base_bgs, 4.5)
  r.fg, r.muted, r.accent, r.urgent = fg, muted, accent, urgent

  -- Keep every ANSI text role readable on base surfaces; callout backgrounds
  -- repair them again against their tinted backgrounds below.
  for i = 0, 15 do
    local key = "ansi" .. i
    local fallback = (i == 0 and bg) or (i == 8 and muted) or accent
    r[key] = readable_against_all(r[key] or fallback, base_bgs, 4.5)
  end

  local callout_texts = { fg, muted }
  r.quote_bg = surface
  r.code_bg = surface_alt
  r.table_bg = surface_alt
  r.inline_code_bg = surface_alt
  r.callout_note_bg = tinted_bg(surface, r.ansi4 or accent, 0.18, callout_texts, 4.5)
  r.callout_tip_bg = tinted_bg(surface, r.ansi2 or accent, 0.18, callout_texts, 4.5)
  r.callout_warning_bg = tinted_bg(surface, r.ansi3 or accent, 0.18, callout_texts, 4.5)
  r.callout_danger_bg = tinted_bg(surface, r.urgent or accent, 0.22, callout_texts, 4.5)
  r.callout_important_bg = tinted_bg(surface, r.ansi5 or accent, 0.18, callout_texts, 4.5)

  local content_bgs = {
    bg, surface, surface_alt,
    r.callout_note_bg, r.callout_tip_bg, r.callout_warning_bg,
    r.callout_danger_bg, r.callout_important_bg,
  }
  -- Every foreground/text role, including syntax ANSI roles, must stay readable
  -- on every content background (normal surfaces, code/table blocks, callouts).
  r.fg = readable_against_all(fg, content_bgs, 4.5)
  r.muted = readable_against_all(muted, content_bgs, 4.5)
  r.accent = readable_against_all(accent, content_bgs, 4.5)
  r.urgent = readable_against_all(urgent, content_bgs, 4.5)
  for i = 0, 15 do
    local key = "ansi" .. i
    r[key] = readable_against_all(r[key], content_bgs, 4.5)
  end

  -- Recompute accent foreground after the final accent repair so accent fills
  -- always retain readable text.
  local accent_fg = p.accent_fg or r.accent_fg
  if not (accent_fg and Auto.contrast(accent_fg, r.accent) >= 4.5) then
    accent_fg = Auto.accent_foreground(r.accent, appearance)
  end
  r.accent_fg = accent_fg

  r.inline_code_fg = readable(r.ansi3 or mix(r.accent, r.fg, 0.55), r.inline_code_bg, 4.5)
  r.quote_fg = readable(mix(r.fg, r.muted, 0.45), r.quote_bg, 4.5)
  r.code_fg = readable(r.fg, r.code_bg, 4.5)

  local h1 = r.accent
  local h2 = mix(r.accent, r.fg, 0.12)
  local h3 = mix(r.accent, r.fg, 0.24)
  local h4 = mix(r.accent, r.fg, 0.36)
  local h5 = mix(r.accent, r.fg, 0.48)
  r.h1 = readable_against_all(h1, content_bgs, 4.5)
  r.h2 = readable_against_all(h2, content_bgs, 4.5)
  r.h3 = readable_against_all(h3, content_bgs, 4.5)
  r.h4 = readable_against_all(h4, content_bgs, 4.5)
  r.h5 = readable_against_all(h5, content_bgs, 4.5)
  r.h6 = readable_against_all(r.muted, content_bgs, 4.5)

  r.link = readable_against_all(r.accent, content_bgs, 4.5)
  r.wikilink = readable_against_all(
    mix(r.accent, r.ansi4 or r.accent, 0.55), content_bgs, 4.5)
  r.footnote = readable_against_all(r.ansi4 or r.accent, content_bgs, 4.5)

  r.search_match_bg = r.ansi3 or r.accent
  r.search_match_fg = readable(bg, r.search_match_bg, 4.5)
  r.search_current_bg = r.ansi2 or r.accent
  r.search_current_fg = readable(bg, r.search_current_bg, 4.5)
  r.replace_flash_bg = tinted_bg(bg, r.ansi2 or r.accent, 0.35,
    { r.fg, r.muted, r.accent, r.link, r.wikilink }, 4.5)
  return r
end

local function add_prefixed(out, prefix, roles)
  for _, key in ipairs(ROLE_KEYS) do
    out[prefix .. key] = roles[key]
  end
end

function M.vars(t, light, dark)
  local vars = {
    mode = t.appearance == "light" and "light" or "dark",
    corner_radius = tostring(tonumber(t.corner_radius) or 5),
    spacing = tostring(tonumber(t.spacing) or 10),
    padding = tostring(tonumber(t.padding) or 10),
  }
  local lr = M.roles(light)
  local dr = M.roles(dark)
  add_prefixed(vars, "light_", lr)
  add_prefixed(vars, "dark_", dr)
  return vars, lr, dr
end

return M
