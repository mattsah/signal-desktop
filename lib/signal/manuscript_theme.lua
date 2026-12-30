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

function M.roles(p)
  local r = {}
  for _, key in ipairs(ROLE_KEYS) do r[key] = p[key] end
  local fg = p.fg or "#e8e4e3"
  local accent = p.accent or "#f05a56"
  local surface = p.surface or "#251d1b"
  local surface_alt = p.surface_alt or "#362a26"
  local bg = p.bg or "#161210"
  local muted = p.muted or "#b2a49f"
  r.h1 = accent
  r.h2 = mix(accent, fg, 0.12)
  r.h3 = mix(accent, fg, 0.24)
  r.h4 = mix(accent, fg, 0.36)
  r.h5 = mix(accent, fg, 0.48)
  r.h6 = muted
  r.inline_code_fg = p.ansi3 or mix(accent, fg, 0.55)
  r.inline_code_bg = surface_alt
  r.quote_fg = mix(fg, muted, 0.45)
  r.quote_bg = surface
  r.callout_note_bg = mix(surface, p.ansi4 or accent, 0.18)
  r.callout_tip_bg = mix(surface, p.ansi2 or accent, 0.18)
  r.callout_warning_bg = mix(surface, p.ansi3 or accent, 0.18)
  r.callout_danger_bg = mix(surface, p.urgent or accent, 0.22)
  r.callout_important_bg = mix(surface, p.ansi5 or accent, 0.18)
  r.code_bg = surface_alt
  r.code_fg = fg
  r.table_bg = surface_alt
  r.link = accent
  r.wikilink = mix(accent, p.ansi4 or accent, 0.55)
  r.footnote = p.ansi4 or accent
  r.search_match_bg = p.ansi3 or accent
  r.search_match_fg = bg
  r.search_current_bg = p.ansi2 or accent
  r.search_current_fg = bg
  r.replace_flash_bg = mix(bg, p.ansi2 or accent, 0.35)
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
