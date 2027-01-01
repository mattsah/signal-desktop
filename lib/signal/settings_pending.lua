-- Pending desktop reload state for Signal Settings.
--
-- Settings writes theme.conf immediately so controls and structural page
-- rebuilds reflect the current values, but desktop reloads (theme render,
-- fades, Waybar/Mako/Niri reloads) are coalesced into one reload when the
-- Settings window closes. This module only merges those reload options; it
-- has no GTK/lgi dependencies so it can be tested directly.
local M = {}

local Changes = require("signal.settings_changes")

local function skip_waybar_for(opts)
  return opts.skip_waybar == true
end

local function skip_mako_for(opts)
  return opts.skip_mako == true
end

local function skip_waybar_fade_for(opts)
  return opts.skip_waybar == true or opts.skip_waybar_fade == true
end

-- Merge a new apply request into the pending reload options. Flags that skip
-- a surface are only preserved when every queued change skipped it; a fade is
-- requested when any queued change asked for (or defaulted to) one. Wallpaper
-- restarts always win over skip_wallpaper.
function M.merge(pending, opts)
  opts = opts or {}
  local restart = opts.restart_wallpaper == true
  local skip_waybar = skip_waybar_for(opts)
  local skip_mako = skip_mako_for(opts)
  local skip_waybar_fade = skip_waybar_fade_for(opts)
  local fade = opts.fade ~= false
  local rebuild = opts.rebuild == true
  -- A specialized renderer (lock-only or clock-only) is valid only while every
  -- queued change uses the same one; mixing with a full-theme change falls back
  -- to the full theme renderer.
  local render_mode = opts.render_mode or "full"
  if not pending then
    return {
      restart_wallpaper = restart,
      skip_waybar = skip_waybar,
      skip_waybar_fade = skip_waybar_fade,
      skip_mako = skip_mako,
      fade = fade,
      rebuild = rebuild,
      render_mode = render_mode,
    }
  end
  pending.restart_wallpaper = pending.restart_wallpaper or restart
  pending.skip_waybar = pending.skip_waybar and skip_waybar
  pending.skip_waybar_fade = pending.skip_waybar_fade and skip_waybar_fade
  pending.skip_mako = pending.skip_mako and skip_mako
  pending.fade = pending.fade or fade
  pending.rebuild = pending.rebuild or rebuild
  if (pending.render_mode or "full") ~= render_mode then
    pending.render_mode = "full"
  end
  return pending
end

function M.has_pending(pending)
  return pending ~= nil
end

-- Classify a setting change against the committed (original) raw values.
-- Returns "original" when the setting's current value matches its original
-- (including numeric formatting equivalents), "changed" when it differs, and
-- "untracked" when the setting isn't backed by a theme.conf raw key (or has no
-- original value to compare against). Untracked settings always count as a
-- pending change.
--
-- All display settings (position, scale, mode, primary, arrangement, …) live in
-- the single display_outputs JSON key, so they diff together as one value.
function M.diff_state(setting, current_raw, original_raw)
  local raw_key
  if setting:match("^color:") then
    raw_key = setting:sub(7)
  elseif setting:match("^display:") then
    raw_key = "display_outputs"
  else
    raw_key = setting
  end
  if original_raw[raw_key] == nil then return "untracked" end
  if Changes.same_value(current_raw[raw_key], original_raw[raw_key]) then
    return "original"
  end
  return "changed"
end

return M
