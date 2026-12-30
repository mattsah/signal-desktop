-- Material Icons glyph helpers for Signal's Cairo/Pango UIs.
local lgi = require("lgi")
local Pango = lgi.require("Pango", "1.0")
local PangoCairo = lgi.require("PangoCairo", "1.0")
local UIKit = require("signal.uikit")

local M = {}

M.FAMILY = "Material Icons"

-- Absolute-size descriptor so icon size scales directly with the interface
-- font pixel size (independent of DPI-font-point quirks).
function M.desc(px, bold)
  local d = Pango.FontDescription()
  d:set_family(M.FAMILY)
  d:set_absolute_size(math.max(6, px) * Pango.SCALE)
  if bold then d:set_weight(Pango.Weight.BOLD) end
  return d
end

function M.layout(cr, glyph, desc, max_w)
  local layout = UIKit.layout_text(cr, glyph or "", desc, max_w)
  return layout
end

function M.size(cr, glyph, desc)
  local layout = M.layout(cr, glyph, desc)
  local w, h = layout:get_pixel_size()
  return layout, w, h
end

-- Draw a glyph centered by its actual ink bounds so Material Icons line up
-- optically with text and with each other.
function M.draw_centered(cr, glyph, cx, cy, desc, hex, alpha)
  local layout = M.layout(cr, glyph, desc)
  local ink = layout:get_pixel_extents()
  UIKit.set_color(cr, hex, alpha)
  cr:move_to(math.floor(cx - ink.x - ink.width / 2 + 0.5),
             math.floor(cy - ink.y - ink.height / 2 + 0.5))
  PangoCairo.show_layout(cr, layout)
  return ink.width, ink.height
end

function M.draw_text(cr, glyph, x, y, desc, hex, alpha)
  local layout = M.layout(cr, glyph, desc)
  UIKit.set_color(cr, hex, alpha)
  cr:move_to(x, y)
  PangoCairo.show_layout(cr, layout)
  return layout
end

return M
