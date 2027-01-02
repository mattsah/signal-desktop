-- Shared GTK3 stylesheet for Signal Settings and Settings-hosted dialogs.
local T = require("signal.theme")

local M = {}

local GUI_CSS = [=[
* { font-family: "{{font}}"; font-size: {{font_size}}pt; }
window, .background { background-color: {{bg}}; color: {{fg}}; }
/* The window CSS node is the content area under the headerbar; rounding all
   four corners cuts a rounded notch into the top of the right pane. Round only
   the bottom corners here; the headerbar rounds the top outer corners. */
window.csd, window.solid-csd { border-radius: 0 0 {{corner_radius}}px {{corner_radius}}px; }
window.sig-layer-window { background-color: transparent; }
.sig-layer-root { background-color: transparent; }
.sig-layer-panel { background-color: {{bg}}; border: 1px solid {{border}}; border-radius: {{corner_radius}}px; }
decoration { border-radius: {{corner_radius}}px; box-shadow: none; margin: 0; }
headerbar { background-image: none; background-color: {{bg}}; border: none; border-radius: {{corner_radius}}px {{corner_radius}}px 0 0; box-shadow: none; min-height: {{titlebar_height}}px; padding: 0 {{window_padding}}px; }
headerbar button { background-image: none; background-color: transparent; border: none; border-radius: 999px; box-shadow: none; color: {{fg}}; text-shadow: none; -gtk-icon-shadow: none; min-width: {{titlebutton_min}}px; min-height: {{titlebutton_min}}px; padding: {{titlebutton_pad}}px; margin: 0 {{spacing}}px; }
headerbar button:hover { background-color: {{surface_alt}}; color: {{fg}}; }
headerbar button:active { background-color: {{accent}}; color: {{accent_fg}}; }
headerbar button.titlebutton.close { background-color: {{surface_alt}}; color: {{fg}}; margin-right: 0; }
headerbar button.titlebutton.close:hover { background-color: {{border}}; color: {{fg}}; }
.sig-title { color: {{fg}}; font-weight: 600; }
.sig-sidebar { background-color: {{bg}}; border-right: none; }
.sig-side-title { color: {{accent}}; font-weight: 600; }
.sig-side-version { color: {{muted}}; }
.sig-card { background-color: {{surface}}; border: none; border-radius: {{corner_radius}}px; }
.sig-section { color: {{accent}}; font-weight: 600; }
.sig-subsection, .sig-subsubsection { color: {{fg}}; font-weight: 600; }
.sig-label { color: {{muted}}; }
.sig-value { color: {{fg}}; }
.sig-help { color: {{muted}}; }
.sig-status { color: {{muted}}; }
.sig-footer { color: {{muted}}; }
.sig-status.sig-error { color: {{urgent}}; }
.sig-value.sig-ok { color: {{fg}}; }
.sig-value.sig-info { color: {{accent}}; }
.sig-value.sig-warn { color: {{urgent}}; }
.sig-value.sig-error { color: {{urgent}}; }
button.sig-nav, button.sig-pill, button.sig-action { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: none; border-radius: {{corner_radius}}px; box-shadow: none; text-shadow: none; -gtk-icon-shadow: none; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
button.sig-nav { background-color: transparent; border: none; color: {{muted}}; padding: {{button_padding_half}}px {{button_padding}}px; }
button.sig-nav:hover { background-color: {{surface_alt}}; color: {{fg}}; }
button.sig-pill:hover, button.sig-action:hover { background-color: {{border}}; color: {{fg}}; }
button.sig-nav:checked, button.sig-pill:checked { background-color: {{accent}}; color: {{accent_fg}}; }
button.sig-action.sig-primary { background-color: {{accent}}; color: {{accent_fg}}; }
button.sig-action.sig-primary:hover { background-color: {{accent}}; color: {{accent_fg}}; }
button.sig-action.sig-danger { background-color: {{surface_alt}}; color: {{urgent}}; }
button.sig-action.sig-danger:hover { background-color: {{urgent}}; color: {{bg}}; }
button.sig-prompt { background-image: none; background-color: transparent; border: none; border-radius: {{corner_radius}}px; box-shadow: none; padding: 0; margin: 0; min-width: 0; min-height: 0; }
button.sig-prompt:hover { background-color: transparent; }
button.sig-prompt:focus { box-shadow: inset 0 0 0 1px {{accent}}; }
button.sig-conn { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: none; border-radius: {{corner_radius}}px; box-shadow: none; text-shadow: none; -gtk-icon-shadow: none; padding: {{button_padding}}px; }
button.sig-conn:hover { background-color: {{surface}}; }
button.sig-conn.sig-selected { background-color: {{surface}}; box-shadow: inset 3px 0 0 {{accent}}; }
.sig-conn-title { color: {{fg}}; font-weight: 600; }
.sig-conn-sub { color: {{muted}}; }
.sig-conn-active { color: {{accent}}; }
.sig-startup { background-color: {{surface_alt}}; border-radius: {{corner_radius}}px; padding: {{button_padding}}px; }
.sig-startup-title { color: {{fg}}; font-weight: 600; }
.sig-startup-sub { color: {{muted}}; }
.sig-stepper { background-color: {{surface_alt}}; border: none; border-radius: {{corner_radius}}px; }
.sig-stepper button { background-image: none; background-color: transparent; color: {{fg}}; border: none; border-radius: {{corner_radius}}px; box-shadow: none; min-width: 0; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
.sig-stepper button:hover { background-color: {{accent}}; color: {{accent_fg}}; }
.sig-step-value { color: {{fg}}; font-weight: 600; padding: 0 {{spacing}}px; }
.sig-scale-value { color: {{fg}}; font-weight: 600; }
button.wp-card { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: none; border-radius: {{corner_radius}}px; padding: {{window_padding}}px; box-shadow: none; }
button.wp-card:hover { background-color: {{surface}}; box-shadow: 0 0 0 1px {{accent}}; }
button.wp-card.wp-add { background-color: {{surface_alt}}; }
.wp-add-plus { color: {{accent}}; font-weight: 600; }
.wp-name { color: {{muted}}; }
button.wp-card.wp-selected { background-color: {{surface}}; box-shadow: inset 0 0 0 2px {{accent}}; }
button.wp-card.wp-selected .wp-name { color: {{accent}}; }
entry, spinbutton { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: 1px solid transparent; border-radius: {{corner_radius}}px; box-shadow: none; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
entry:focus, spinbutton:focus { border-color: {{accent}}; }
entry image { margin-right: {{spacing}}px; }
combobox button { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: 1px solid transparent; border-radius: {{corner_radius}}px; box-shadow: none; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
combobox button:hover { background-color: {{surface}}; border-color: transparent; }
combobox arrow { color: {{muted}}; }
combobox menu menuitem { padding: {{button_padding_half}}px {{button_padding}}px; min-height: 0; border-radius: {{corner_radius}}px; }
button.sig-picker { background-image: none; background-color: {{surface_alt}}; color: {{fg}}; border: 1px solid transparent; border-radius: {{corner_radius}}px; box-shadow: none; text-shadow: none; -gtk-icon-shadow: none; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
button.sig-picker:hover { background-color: {{surface}}; border-color: transparent; }
button.sig-picker label { color: {{fg}}; }
popover.sig-popover, popover.sig-popover.background { background-color: {{surface_alt}}; color: {{fg}}; border: 1px solid {{muted}}; border-radius: {{corner_radius}}px; box-shadow: none; padding: 0; }
.sig-picker-box { padding: {{window_padding}}px; }
.sig-picker-list, .sig-picker-list viewport { background-color: transparent; border: none; }
button.sig-picker-item { background-image: none; background-color: transparent; color: {{fg}}; border: none; border-radius: {{corner_radius}}px; box-shadow: none; text-shadow: none; min-height: 0; padding: {{button_padding_half}}px {{button_padding}}px; }
button.sig-picker-item:hover { background-color: {{accent}}; color: {{accent_fg}}; }
button.sig-picker-item:hover label { color: {{accent_fg}}; }
scale trough { background-color: {{surface_alt}}; border: none; border-radius: {{corner_radius}}px; min-height: {{spacing_half}}px; }
scale highlight { background-color: {{accent}}; border-radius: {{corner_radius}}px; }
scale slider { background-image: none; background-color: {{accent}}; border: none; border-radius: {{corner_radius}}px; min-width: 16px; min-height: 16px; margin: -{{spacing_half}}px; box-shadow: none; }
colorbutton button { background-image: none; background-color: {{surface_alt}}; border: 1px solid transparent; border-radius: {{corner_radius}}px; padding: 0; min-width: 34px; min-height: 24px; box-shadow: none; }
colorbutton button:hover { background-color: {{surface}}; border-color: transparent; }
switch { background-color: {{surface_alt}}; border: none; border-radius: 999px; min-width: 34px; min-height: 18px; padding: 0; box-shadow: none; }
switch:checked { background-color: {{accent}}; border: none; }
switch slider { background-color: {{muted}}; border: none; border-radius: 999px; min-width: 14px; min-height: 14px; margin: 2px; box-shadow: none; }
switch:checked slider { background-color: {{accent_fg}}; }
separator { background-color: {{border}}; min-height: 1px; min-width: 1px; }
scrolledwindow, viewport { background-color: transparent; border: none; }
scrollbar, scrollbar.vertical, scrollbar.horizontal { background-color: transparent; border: none; padding: 0; margin: 0; }
scrollbar.vertical { min-width: {{scrollbar_thickness}}px; }
scrollbar trough { background-color: {{scroll_track_rgba}}; border: none; border-radius: 999px; padding: 0; margin: 0; min-width: {{scrollbar_thickness}}px; }
scrollbar button, scrollbar button.up, scrollbar button.down, scrollbar button.left, scrollbar button.right { background-image: none; background-color: transparent; border: none; box-shadow: none; -gtk-icon-source: none; color: transparent; min-width: 0; min-height: 0; padding: 0; margin: 0; }
scrollbar slider { background-color: {{scroll_thumb_rgba}}; border-radius: 999px; min-width: {{scrollbar_thickness}}px; min-height: 24px; margin: 0; border: none; }
scrollbar slider:hover { background-color: {{accent}}; }
]=]

function M.css_for(t)
  local m = T.mapping(t)
  return (GUI_CSS:gsub("{{([%w_]+)}}", function(key)
    return tostring(m[key] or "")
  end))
end

return M
