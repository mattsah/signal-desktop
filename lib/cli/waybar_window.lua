-- `signal-de waybar-window`: JSON line for Waybar's clickable custom/window module.
-- It always renders a clickable search glyph, switching to a mouse-pointer
-- glyph before the label when a focused window has a title/app id.
local U = require("signal.util")
local Json = require("signal.json")

local M = {}

M.SEARCH_GLYPH = "\u{e8b6}"   -- search
M.POINTER_GLYPH = "\u{e762}"  -- ads_click / mouse pointer
M.MAX_LABEL = 240
M.TOOLTIP = "Search and switch between open windows"

local function xml_escape(text)
  return tostring(text or "")
    :gsub("&", "&amp;")
    :gsub("<", "&lt;")
    :gsub(">", "&gt;")
    :gsub('"', "&quot;")
    :gsub("'", "&apos;")
end

local function truncate_label(text, max_chars)
  max_chars = tonumber(max_chars) or M.MAX_LABEL
  if max_chars <= 0 or not utf8 or not utf8.len then return text end
  local len = utf8.len(text)
  if not len or len <= max_chars then return text end
  local cut = utf8.offset(text, max_chars)
  if not cut then return text end
  return text:sub(1, cut - 1) .. "…"
end

local function icon_markup(glyph, rise)
  return '<span font_family="Material Icons" rise="' ..
    tostring(rise or 0) .. '">' .. glyph .. '</span>'
end

local function icon_ref(font)
  return '<span font_family="' .. xml_escape(font or "Source Sans Pro") ..
    '" foreground="#00000000">\u{200b}</span>'
end

-- Pure payload renderer for Waybar and fixture tests. A focused window with a
-- non-empty title (or app id fallback) shows the pointer glyph and label;
-- otherwise the module shows just the search glyph so it stays clickable.
function M.payload(win, opts)
  opts = opts or {}
  local focused = type(win) == "table" and win.is_focused ~= false
  local label = ""
  if focused then
    label = U.trim(win.title or "")
    if label == "" then label = U.trim(win.app_id or "") end
  end
  label = truncate_label(label, opts.max_label)
  local has_label = label ~= ""
  local glyph = has_label and M.POINTER_GLYPH or M.SEARCH_GLYPH
  local text = icon_markup(glyph, opts.rise)
  if has_label then
    text = text .. "\u{2002}" .. xml_escape(label)
  else
    text = text .. icon_ref(opts.font)
  end
  return {
    text = text,
    tooltip = M.TOOLTIP,
    class = has_label and "focused" or "empty",
  }
end

local function load_icon_defaults()
  local ok, raw = pcall(function() return require("signal.theme").load_raw() end)
  if not ok or type(raw) ~= "table" then raw = {} end
  local font_size = tonumber(raw.font_size) or 12
  local font_px = font_size * 96 / 72
  return {
    rise = -math.floor(font_px * 0.225 * 1024 + 0.5),
    font = raw.font or "Source Sans Pro",
  }
end

function M.main(args)
  args = args or {}
  for _, a in ipairs(args) do
    if a == "--help" or a == "-h" then
      print("Usage: signal-de-waybar-window")
      print("  Emits the Waybar focused-window/search module JSON payload.")
      return
    end
  end
  local win = nil
  local p = io.popen("LC_ALL=C niri-sde msg --json focused-window 2>/dev/null", "r")
  if p then
    local out = p:read("*a") or ""
    p:close()
    if out ~= "" then
      local ok, data = pcall(Json.decode, out)
      if ok and type(data) == "table" then win = data end
    end
  end
  local opts = load_icon_defaults()
  io.write(Json.encode(M.payload(win, opts)), "\n")
end

return M
