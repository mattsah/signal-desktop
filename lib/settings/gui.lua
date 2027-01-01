-- Signal Settings — a real GTK3 GUI with a flat TUI / Waybar / Fuzzel aesthetic.
-- Runs under Lua 5.3 + lua-lgi; all layout and actions are Lua, styling is CSS
-- generated from the active Signal palette.
local lgi = require("lgi")
local cairo = lgi.cairo
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local Pango = lgi.require("Pango", "1.0")
local PangoCairo = lgi.require("PangoCairo", "1.0")
local GdkPixbuf = lgi.require("GdkPixbuf", "2.0")

local S = require("signal")
local U = require("signal.util")
local UI = require("signal.ui")
local T = require("signal.theme")
local Avatar = require("signal.avatar")
local UserAccount = require("signal.user_account")
local Icons = require("signal.icons")
local DT = require("signal.datetime")
local IconThemes = require("signal.icon_themes")
local Auto = require("signal.autotheme")
local W = require("signal.wallpaper")
local WP = require("signal.wallpapers")
local LoginBg = require("signal.login_bg")
local R = require("signal.reload")
local Apps = require("signal.apps")
local Preferred = require("signal.preferred_apps")
local N = require("signal.network")
local B = require("signal.bluetooth")
local Cal = require("signal.calendar")
local OA = require("signal.online_accounts")
local UIKit = require("signal.uikit")
local Display = require("signal.display")
local Update = require("signal.update")
local Sudo = require("signal.sudo")
local ShellPrompt = require("signal.shell_prompt")
local SettingsPending = require("signal.settings_pending")
local SettingsChanges = require("signal.settings_changes")

local M = {}

local state = {
  refreshing = false,
  rebuild_scheduled = false,
  scale_seq = 0,
  page = "about",
  status = "",
  status_error = false,
  window = nil,
  header = nil,
  provider = nil,
  sidebar_buttons = {},
  content_box = nil,
  scroll_window = nil,
  status_label = nil,
  theme = nil,
  raw = nil,
  stepper_widgets = {},
  wp_deck = nil,
  scroll_controller = nil,
  scroll_focus_widgets = {},
  hover_scroll_widget = nil,
  network_selected = nil,
  network_edit = nil,
  network_form = nil,
  network_confirm_delete = false,
  network_error = "",
  network_notice = "",
  network_job = nil,
  bluetooth_selected = nil,
  bluetooth_confirm_forget = false,
  bluetooth_error = "",
  bluetooth_notice = "",
  bluetooth_job = nil,
  accounts_selected = nil,
  accounts_edit = nil,
  accounts_form = nil,
  accounts_confirm_delete = false,
  accounts_error = "",
  accounts_notice = "",
  update_poll_id = nil,
  update_prompted = nil,
  bluetooth_poll_id = nil,
  profile_flush = nil,
  pending_apply = nil,
  pending_changes = {},
  pending_anon = 0,
  touched_settings = {},
  original_raw = nil,
  original_conf_text = nil,
  avatar_changed = false,
  avatar_backup = nil,
  restore_scroll = nil,
  footer = nil,
  footer_label = nil,
  apply_button = nil,
  reset_button = nil,
  external_picker = false,
}

local SIDEBAR = {
  { id = "about", label = "About" },
  { id = "appearance", label = "Theme" },
  { id = "windows", label = "Windows" },
  { id = "display", label = "Display" },
  { id = "notifications", label = "Notifications" },
  { id = "applications", label = "Applications" },
  { id = "datetime", label = "Date & time" },
  { id = "network", label = "Network" },
  { id = "bluetooth", label = "Bluetooth" },
  { id = "power", label = "Power" },
  { id = "lockscreen", label = "Lockscreen" },
  { id = "accounts", label = "Account" },
}

-- Layout metrics derived directly from the three Layout settings.
local function metrics()
  local t = state.theme or {}
  local sp = math.max(1, tonumber(t.spacing) or 10)
  local pd = tonumber(t.padding) or 10
  local fs = tonumber(t.font_size) or 12
  local window_pad = math.floor(pd * 2 + 0.5)
  local button_pad = math.floor(pd * 1.5 + 0.5)
  local button_pad_v = math.floor(button_pad / 2 + 0.5)
  local tb_icon = math.max(16, fs * 2)
  local tb_pad = math.max(3, math.floor(pd * 0.4 + 0.5))
  local tb_size = tb_icon + 2 * tb_pad
  local sb_w = math.max(2, math.floor(sp / 4 + 0.5))
  -- Inset the scrollbar so its center sits under the titlebar close button
  -- while the window's outer padding stays derived from Padding.
  local scroll_inset = math.floor(window_pad + tb_size / 2 - sb_w / 2 + 0.5)
  return {
    spacing = sp,
    padding = pd,
    window_pad = window_pad,
    button_pad = button_pad,
    button_pad_v = button_pad_v,
    scroll_inset = scroll_inset,
  }
end

local function measure_text(text, bold)
  local t = state.theme or {}
  local family = t.font or "Source Sans Pro"
  local size = tonumber(t.font_size) or 12
  local surface = cairo.ImageSurface(cairo.Format.ARGB32, 8, 8)
  local cr = cairo.Context(surface)
  local desc = Pango.FontDescription()
  desc:set_family(family)
  desc:set_size(math.floor(size * Pango.SCALE + 0.5))
  if bold then desc:set_weight(Pango.Weight.BOLD) end
  local layout = PangoCairo.create_layout(cr)
  layout:set_font_description(desc)
  layout:set_text(tostring(text or ""), -1)
  local w = layout:get_pixel_size()
  return w or 0
end

-- Sidebar width is derived from the longest fixed sidebar label (section
-- names, product title, version) plus that label's spacing and button padding.
-- It never depends on the active page, so titles stay fixed left while the
-- right pane takes all remaining window width.
local function sidebar_width(wm)
  local gutter = wm.window_pad + wm.spacing
  local nav_margin = math.max(0, gutter - wm.button_pad)
  local max_w = measure_text("Signal Desktop", true) + 2 * gutter
  for _, item in ipairs(SIDEBAR) do
    local w = measure_text(item.label, false) + 2 * nav_margin + 2 * wm.button_pad
    if w > max_w then max_w = w end
  end
  local version_w = measure_text("Version " .. S.VERSION, false) + 2 * gutter
  if version_w > max_w then max_w = version_w end
  return math.ceil(max_w + 1)
end

local rounded_rect = UIKit.rounded_rect

local function launch_wallpapers()
  local helper = U.which("signal-de-wallpapers") or (S.ROOT .. "/bin/signal-de-wallpapers")
  U.spawn_detached(U.shell_quote(helper))
end

local function sidebar_index_for(page)
  if page == "theme" then page = "appearance" end
  if page == "account" then page = "accounts" end
  if page == "screenlocks" then page = "lockscreen" end
  for i, item in ipairs(SIDEBAR) do
    if item.id == page then return i end
  end
  return 1
end

-- ---------------------------------------------------------------------------
-- Styling
-- ---------------------------------------------------------------------------

local GUI_CSS = [=[
* { font-family: "{{font}}"; font-size: {{font_size}}pt; }
window, .background { background-color: {{bg}}; color: {{fg}}; }
/* The window CSS node is the content area under the headerbar; rounding all
   four corners cuts a rounded notch into the top of the right pane. Round only
   the bottom corners here; the headerbar rounds the top outer corners. */
window.csd, window.solid-csd { border-radius: 0 0 {{corner_radius}}px {{corner_radius}}px; }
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
.sig-subsection { color: {{fg}}; font-weight: 600; }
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

local function css_for(t)
  local m = T.mapping(t)
  return (GUI_CSS:gsub("{{([%w_]+)}}", function(key)
    return tostring(m[key] or "")
  end))
end

local function update_css()
  local ok, err = pcall(function()
    local css = css_for(state.theme)
    state.provider:load_from_data(css, #css)
  end)
  if not ok then io.stderr:write("signal-de-settings: CSS error: " .. tostring(err) .. "\n") end
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function set_status(text, is_error)
  state.status = text or ""
  state.status_error = is_error == true
  if state.status_label then
    state.status_label:set_text(state.status)
    local sc = state.status_label:get_style_context()
    if state.status_error then sc:add_class("sig-error") else sc:remove_class("sig-error") end
  end
end

-- Defer heavy work (reloads, CSS provider changes, rebuilds) out of GTK
-- signal handlers so widgets are never mutated during their own events.
local function defer(fn)
  GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
    local ok, err = xpcall(fn, debug.traceback)
    if not ok then
      io.stderr:write("signal-de-settings: " .. tostring(err) .. "\n")
      local f = io.open(S.LOGS .. "/settings.log", "a")
      if f then
        f:write(os.date("[%Y-%m-%d %H:%M:%S] ") .. tostring(err) .. "\n")
        f:close()
      end
      set_status("Settings error — see ~/.cache/signal-de/logs/settings.log", true)
    end
    return false
  end)
end

local update_footer

-- Apply a queued visual change to the live desktop. Settings changes are
-- coalesced while the window is open and flushed once on close; this runs only
-- for that final flush (or when no Settings window is open).
local function apply_now(opts)
  opts = opts or {}
  -- Nearly every live setting change uses a short full-screen fade through the
  -- background snapshot: fade out, apply behind it, settle briefly, fade in.
  -- Full wallpaper/palette changes get a slightly longer repaint margin.
  local fade = opts.fade ~= false
  local settle = opts.fade_settle
  if settle == nil then
    settle = opts.restart_wallpaper and 0.22 or 0.10
  end
  local render_fn = opts.render_fn
  if not render_fn then
    if opts.render_mode == "lock" then
      render_fn = function() return T.render_lock() end
    elseif opts.render_mode == "clock" then
      render_fn = function() return T.render_clock_settings(T.load()) end
    end
  end
  local ok = R.reload(function(line)
    if opts.verbose then set_status(line) end
  end, {
    silent = true,
    skip_wallpaper = not opts.restart_wallpaper,
    skip_waybar = opts.skip_waybar == true,
    skip_waybar_fade = opts.skip_waybar == true or opts.skip_waybar_fade == true,
    skip_mako = opts.skip_mako == true,
    fade = fade,
    fade_settle = settle,
    render_fn = render_fn,
    after_render = function()
      if state.avatar_changed then
        state.avatar_changed = false
        if type(state.avatar_backup) == "string" and U.exists(state.avatar_backup) then
          os.remove(state.avatar_backup)
        end
        state.avatar_backup = nil
      end
      state.touched_settings = {}
      if not state.window then return end
      state.theme = opts.theme_override or T.load()
      state.raw = T.load_raw()
      state.original_raw = state.raw
      state.original_conf_text = U.read(T.conf_path())
      update_css()
      if opts.rebuild then
        rebuild_all()
      end
      if opts.after then pcall(opts.after) end
      update_footer()
    end,
  })
  if not ok then
    set_status("Apply failed — see ~/.cache/signal-de/logs", true)
    return false
  end
  return true
end

-- Refresh only the Settings window itself for structural changes (for example
-- switching Manual palette mode so colour pickers appear) without reloading
-- the desktop. Deferred desktop refreshes happen once when the window closes.
local function refresh_settings_ui(opts)
  if not state.window then return end
  if opts.rebuild then
    state.theme = opts.theme_override or T.load()
    state.raw = T.load_raw()
    update_css()
    rebuild_all()
    if opts.after then pcall(opts.after) end
  elseif opts.theme_override or opts.after then
    state.theme = opts.theme_override or T.load()
    state.raw = T.load_raw()
    update_css()
    if opts.after then pcall(opts.after) end
  end
end

local setting_spec

local function has_resettable_changes()
  if state.avatar_changed then return true end
  if not state.touched_settings or next(state.touched_settings) == nil then
    return false
  end
  local ok, current = pcall(T.load_raw)
  if not ok then return true end
  local baseline = state.original_raw or {}
  for id in pairs(state.touched_settings) do
    local spec = setting_spec(id)
    if spec and SettingsChanges.dirty(spec, current, baseline) then
      return true
    end
  end
  return false
end

update_footer = function()
  if not state.footer or not state.footer_label then return end
  local count = 0
  for _ in pairs(state.pending_changes or {}) do count = count + 1 end
  if count > 0 then
    state.footer_label:set_text(tostring(count) ..
      (count == 1 and " setting" or " settings") ..
      " will apply on close [esc]")
  else
    state.footer_label:set_text(" ")
  end
  local resettable = has_resettable_changes()
  if state.apply_button then
    state.apply_button:set_opacity(count > 0 and 1 or 0)
    state.apply_button:set_sensitive(count > 0)
  end
  if state.reset_button then
    state.reset_button:set_opacity(resettable and 1 or 0)
    state.reset_button:set_sensitive(resettable)
  end
end

local function refresh_idle_service()
  local ok = require("signal.idle").refresh(function(line)
    io.stderr:write("signal-de-settings: " .. line .. "\n")
  end)
  return ok
end

local function restart_idle_timer()
  pcall(function() require("signal.quick").clear("keep_awake") end)
  return refresh_idle_service()
end

local function render_profile_identity()
  local logs = {}
  local ok = R.reload(function(line)
    logs[#logs + 1] = line
  end, {
    silent = true,
    skip_wallpaper = true,
    skip_waybar = true,
    skip_mako = true,
    fade = false,
  })
  if not ok then
    io.stderr:write("signal-de-settings: profile render failed: " ..
      table.concat(logs, "; ") .. "\n")
  end
  return ok
end

-- Central settings descriptor table. Every control writes through
-- change_setting(id, updates, opts); deferred (visual) settings are tracked by
-- comparing their owned raw keys against the committed snapshot, coalesced
-- into one pending apply, automatically cleared on revert, and restored by
-- Reset. Immediate (behavior/timing) settings apply via their hook and are
-- never counted in the footer.
local COMMON_THEME = { skip_wallpaper = true, skip_waybar = true, skip_mako = true }
local SETTING_SPECS = {
  appearance = { keys = { "appearance" },
    apply = { restart_wallpaper = true, fade = true }, rebuild = true },
  palette_variant = { keys = { "palette_variant" }, apply = COMMON_THEME, rebuild = true },
  theme_mode = { keys = { "theme_mode", "name" }, apply = COMMON_THEME, rebuild = true },
  icon_theme = { keys = { "icon_theme" }, apply = COMMON_THEME, rebuild = true },
  font = { keys = { "font" }, apply = { skip_wallpaper = true } },
  mono_font = { keys = { "mono_font" },
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true } },
  font_size = { keys = { "font_size" }, apply = { skip_wallpaper = true } },
  mono_size = { keys = { "mono_size" },
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true } },
  corner_radius = { keys = { "corner_radius" }, apply = { skip_wallpaper = true } },
  spacing = { keys = { "spacing" }, apply = { skip_wallpaper = true } },
  padding = { keys = { "padding" }, apply = { skip_wallpaper = true } },
  prompt_style = { keys = { "prompt_style" }, apply = COMMON_THEME },
  wallpaper = { keys = { "wallpaper" }, apply = { restart_wallpaper = true }, rebuild = true },
  wallpaper_mode = { keys = { "wallpaper_mode" },
    apply = { restart_wallpaper = true }, rebuild = true },
  lock_wallpaper = {
    keys = { "login_use_desktop", "login_wallpaper", "login_wallpaper_mode" },
    custom_dirty = function(current, baseline)
      local cur_desktop = tostring(current.login_use_desktop or "1") ~= "0"
      local base_desktop = tostring(baseline.login_use_desktop or "1") ~= "0"
      if cur_desktop ~= base_desktop then return true end
      if cur_desktop then return false end
      return not SettingsChanges.same_value(current.login_wallpaper, baseline.login_wallpaper)
        or not SettingsChanges.same_value(current.login_wallpaper_mode,
          baseline.login_wallpaper_mode)
    end,
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true, fade = false },
    render = "lock",
    rebuild = true,
  },
  niri_shadow = { keys = { "niri_shadow" }, apply = COMMON_THEME, rebuild = true },
  niri_shadow_softness = { keys = { "niri_shadow_softness" }, apply = { skip_wallpaper = true } },
  niri_shadow_spread = { keys = { "niri_shadow_spread" }, apply = { skip_wallpaper = true } },
  niri_shadow_offset_x = { keys = { "niri_shadow_offset_x" }, apply = { skip_wallpaper = true } },
  niri_shadow_offset_y = { keys = { "niri_shadow_offset_y" }, apply = { skip_wallpaper = true } },
  niri_shadow_opacity = { keys = { "niri_shadow_opacity" }, apply = COMMON_THEME },
  win_opacity = { keys = { "win_opacity" }, apply = COMMON_THEME },
  win_inactive_opacity = { keys = { "win_inactive_opacity" }, apply = COMMON_THEME },
  niri_animation_slowdown = { keys = { "niri_animation_slowdown" },
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true, fade = false },
    rebuild = true },
  niri_window_open_ms = { keys = { "niri_window_open_ms" }, apply = { skip_wallpaper = true } },
  niri_window_open_curve = { keys = { "niri_window_open_curve" },
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true, fade = false },
    rebuild = true },
  niri_window_close_ms = { keys = { "niri_window_close_ms" }, apply = { skip_wallpaper = true } },
  niri_window_close_curve = { keys = { "niri_window_close_curve" },
    apply = { skip_wallpaper = true, skip_waybar = true, skip_mako = true, fade = false },
    rebuild = true },
  niri_animation_stiffness = { keys = { "niri_animation_stiffness" },
    apply = { skip_wallpaper = true } },
  niri_workspace_stiffness = { keys = { "niri_workspace_stiffness" },
    apply = { skip_wallpaper = true } },
  focus_model = { keys = { "focus_model" }, apply = COMMON_THEME },
  display_reset_on_resume = { keys = { "display_reset_on_resume" },
    apply = { skip_wallpaper = true, skip_mako = true, skip_waybar_fade = true }, rebuild = true },
  time_format = { keys = { "time_format" },
    apply = { skip_wallpaper = true, skip_mako = true }, render = "clock" },
  date_format = { keys = { "date_format" },
    apply = { skip_wallpaper = true, skip_mako = true }, render = "clock" },
  week_start = { keys = { "week_start" },
    apply = { skip_wallpaper = true, skip_mako = true }, render = "clock" },
  avatar = { keys = {},
    custom_dirty = function() return state.avatar_changed == true end,
    apply = COMMON_THEME, rebuild = true },

  -- Immediate behavior/timing settings (not counted in the footer).
  focus_browser_on_open = { keys = { "focus_browser_on_open" }, immediate = true },
  dim_brightness = { keys = { "dim_brightness" }, immediate = true },
  lock_before_suspend = { keys = { "lock_before_suspend" }, immediate = true,
    after_change = refresh_idle_service, on_reset = refresh_idle_service },
  lock_fade_ms = { keys = { "lock_fade_ms" }, immediate = true },
  profile = { keys = {}, immediate = true, after_change = render_profile_identity },
}
for _, key in ipairs({
  "lock_timeout", "dim_timeout", "screen_off_timeout", "suspend_timeout",
}) do
  SETTING_SPECS[key] = {
    keys = { key }, immediate = true,
    after_change = restart_idle_timer, on_reset = restart_idle_timer,
  }
end
for _, key in ipairs({
  "notifications_calendar", "notifications_calendar_lead",
  "notifications_battery", "notifications_battery_threshold", "notifications_battery_full",
  "notifications_filesystem", "notifications_filesystem_threshold",
  "notifications_filesystem_inode_threshold",
  "notifications_memory", "notifications_memory_threshold",
  "notifications_thermal", "notifications_thermal_threshold",
  "notifications_updates", "notifications_reboot", "notifications_build",
  "notifications_timeout",
}) do
  SETTING_SPECS[key] = { keys = { key }, immediate = true }
end

setting_spec = function(id)
  local spec = SETTING_SPECS[id]
  if spec then return spec end
  if id:match("^color:") then
    local key = id:sub(7)
    return { keys = { key }, apply = COMMON_THEME, rebuild = true }
  end
  if id:match("^display:") then
    local apply_opts
    if id:match(":primary$") then
      apply_opts = { skip_wallpaper = true, skip_waybar_fade = true }
    else
      apply_opts = { skip_wallpaper = true, skip_mako = true, skip_waybar_fade = true }
    end
    return { keys = { "display_outputs" }, apply = apply_opts, rebuild = true }
  end
  return { keys = { id }, apply = { skip_wallpaper = true } }
end

local function descriptor_apply_opts(spec)
  local out = {}
  for k, v in pairs(spec.apply or {}) do out[k] = v end
  if spec.rebuild then out.rebuild = true end
  out.render_mode = spec.render or "full"
  return out
end

local function recompute_pending()
  local current = T.load_raw()
  local baseline = state.original_raw or {}
  local pending = SettingsChanges.pending(state.touched_settings, current, baseline,
    setting_spec)
  state.pending_changes = pending
  state.pending_apply = nil
  for id in pairs(pending) do
    local spec = setting_spec(id)
    local opts = descriptor_apply_opts(spec)
    opts.setting = id
    state.pending_apply = SettingsPending.merge(state.pending_apply, opts)
  end
end

-- Apply a settings edit through the central descriptor table. `updates` is a
-- table of raw theme.conf keys written atomically (or nil when a custom writer
-- such as Display.set already wrote the value). Returns false only when an
-- immediate hook reports failure.
local function change_setting(id, updates, opts)
  opts = opts or {}
  local spec = setting_spec(id)
  if updates ~= nil then T.set_many(updates) end
  state.raw = T.load_raw()
  if opts.before_refresh then pcall(opts.before_refresh, updates) end
  state.touched_settings = state.touched_settings or {}
  state.touched_settings[id] = true
  if spec.immediate then
    local result = true
    if spec.after_change then result = spec.after_change(updates, opts) end
    if opts.after then pcall(opts.after) end
    if state.window then update_footer() end
    return result
  end
  if not state.window then
    local apply_opts = descriptor_apply_opts(spec)
    for k, v in pairs(opts) do apply_opts[k] = v end
    apply_opts.setting = id
    return apply_now(apply_opts)
  end
  recompute_pending()
  update_footer()
  local rebuild = opts.rebuild == true or spec.rebuild == true
  if rebuild or opts.after or opts.theme_override then
    refresh_settings_ui({
      rebuild = rebuild,
      after = opts.after,
      theme_override = opts.theme_override,
    })
  end
  return true
end

-- Apply the coalesced pending changes immediately (the same reload that runs
-- on close), then reset the counter so the footer and Apply button clear.
local function flush_pending()
  local pending = state.pending_apply
  state.pending_apply = nil
  state.pending_changes = {}
  state.pending_anon = 0
  update_footer()
  if pending then apply_now(pending) end
end

-- Discard every change in this window (pending visual changes and immediate
-- behavior edits) by restoring the config text captured at open and running
-- the affected side-effect hooks.
local function reset_pending()
  if not state.window then return end
  local current_before = T.load_raw()
  local baseline = state.original_raw or {}
  local reset_hooks = {}
  for id in pairs(state.touched_settings or {}) do
    local spec = setting_spec(id)
    if spec and spec.immediate and spec.on_reset
        and SettingsChanges.dirty(spec, current_before, baseline) then
      reset_hooks[#reset_hooks + 1] = spec.on_reset
    end
  end
  if state.avatar_changed then
    local face = S.HOME .. "/.face"
    if type(state.avatar_backup) == "string" and U.exists(state.avatar_backup) then
      U.run("cp -f -- " .. U.shell_quote(state.avatar_backup) .. " " ..
        U.shell_quote(face), { log = "/dev/null" })
    elseif state.avatar_backup == false then
      os.remove(face)
    end
    state.avatar_changed = false
  end
  if type(state.avatar_backup) == "string" and U.exists(state.avatar_backup) then
    os.remove(state.avatar_backup)
  end
  state.avatar_backup = nil
  local text = state.original_conf_text
  if text then
    local path = T.conf_path()
    local tmp = path .. ".tmp." .. tostring(os.time()) .. "." ..
      tostring(math.random(100000, 999999))
    if U.write(tmp, text) and os.rename(tmp, path) then
      -- restored
    else
      if U.exists(tmp) then os.remove(tmp) end
      U.write(path, text)
    end
  elseif baseline then
    local updates = {}
    for k, v in pairs(baseline) do updates[k] = v end
    T.set_many(updates)
  end
  state.scale_seq = state.scale_seq + 1
  state.pending_apply = nil
  state.pending_changes = {}
  state.pending_anon = 0
  state.touched_settings = {}
  pcall(function() ShellPrompt.take_force_render() end)
  state.raw = T.load_raw()
  state.theme = T.load()
  update_footer()
  update_css()
  rebuild_all()
  for _, fn in ipairs(reset_hooks) do pcall(fn) end
  pcall(T.render_lock)
  set_status("All changes reset")
end

local function schedule_rebuild(status_text)
  if status_text then set_status(status_text) end
  if state.rebuild_scheduled then return end
  state.rebuild_scheduled = true
  GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
    state.rebuild_scheduled = false
    if state.window then rebuild_all() end
    return false
  end)
end

-- Wheel/trackpad scroll over inputs always scrolls the Settings page and never
-- changes a setting value, even when the underlying widget would normally take
-- scroll events (spin buttons, combo boxes, colour buttons, scales).
local function forward_scroll(widget)
  widget.on_scroll_event = function(_, event)
    local adj = state.scroll_window and state.scroll_window:get_vadjustment()
    if not adj then return true end
    local dir = event.direction
    local ds = tostring(dir)
    local delta = 0
    if dir == 0 or ds == "UP" then
      delta = -64
    elseif dir == 1 or ds == "DOWN" then
      delta = 64
    elseif dir == 4 or ds == "SMOOTH" then
      delta = (tonumber(event.delta_y) or 0) * 64
    end
    if delta ~= 0 then
      local maxv = math.max(0, adj:get_upper() - adj:get_page_size())
      adj:set_value(math.max(0, math.min(maxv, adj:get_value() + delta)))
    end
    return true
  end
  return widget
end

local function make_swatch(hex, w, h)
  w, h = w or 18, h or 14
  local r, g, b = Auto.hex_to_rgb(hex)
  local area = Gtk.DrawingArea({ width_request = w, height_request = h })
  area.on_draw = function(_, cr)
    cr:set_source_rgb(r, g, b)
    cr:rectangle(0, 0, w, h)
    cr:fill()
    return true
  end
  return area
end

local function label(text, class)
  local l = Gtk.Label({ label = text })
  l:set_xalign(0)
  if class then l:get_style_context():add_class(class) end
  return l
end

local function card(box, title)
  local m = metrics()
  local c = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  c:get_style_context():add_class("sig-card")
  c:set_hexpand(true)
  local h = label(title, "sig-section")
  h:set_margin_start(m.window_pad); h:set_margin_end(m.window_pad); h:set_margin_top(m.window_pad)
  c:pack_start(h, false, false, 0)
  local body = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  body:set_margin_start(m.window_pad); body:set_margin_end(m.window_pad); body:set_margin_bottom(m.window_pad)
  c:pack_start(body, false, false, 0)
  box:pack_start(c, false, false, 0)
  return body
end

local function row(label_text, widget)
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  local l = label(label_text, "sig-label")
  l:set_size_request(156, -1)
  box:pack_start(l, false, false, 0)
  if widget then
    if widget.set_hexpand then widget:set_hexpand(true) end
    box:pack_start(widget, true, true, 0)
  end
  return box
end

local function info_row(label_text, value, class)
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  local l = label(label_text, "sig-label")
  l:set_size_request(156, -1)
  box:pack_start(l, false, false, 0)
  local v = label(tostring(value), class or "sig-value")
  v:set_line_wrap(true)
  v:set_hexpand(true)
  box:pack_start(v, true, true, 0)
  return box
end

-- A card subsection: extra space separates it from the previous block while
-- its heading sits tightly with its own contents. Returns the body container.
local function subsection(parent, title)
  local m = metrics()
  local heading_gap = math.max(2, math.floor(m.spacing / 2 + 0.5))
  local section_gap = math.max(m.spacing, heading_gap + 2)
  local wrap = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 0 })
  wrap:set_margin_top(section_gap)
  local heading = label(title, "sig-subsection")
  heading:set_margin_bottom(heading_gap)
  wrap:pack_start(heading, false, false, 0)
  local body = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  wrap:pack_start(body, false, false, 0)
  if parent then parent:pack_start(wrap, false, false, 0) end
  return body
end

local function styled_button(text, classes, on_click, opts)
  opts = opts or {}
  local btn = Gtk.Button({ label = text })
  btn:set_halign(opts.halign or Gtk.Align.START)
  btn:set_valign(opts.valign or Gtk.Align.START)
  for _, cls in ipairs(classes or { "sig-action" }) do
    btn:get_style_context():add_class(cls)
  end
  forward_scroll(btn)
  btn.on_clicked = function()
    if state.refreshing then return end
    if on_click then on_click() end
  end
  return btn
end

-- Standard horizontal action row: left aligned, consistent spacing, and an
-- extra top gap when the buttons occupy their own line beneath fields/content.
local function button_row(opts)
  opts = opts or {}
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  box:set_halign(Gtk.Align.START)
  if opts.own_line then box:set_margin_top(m.spacing) end
  return box
end

local function pill_group(options, current, on_change)
  local box = button_row()
  local buttons = {}
  for _, opt in ipairs(options) do
    local btn = Gtk.ToggleButton({ label = opt.label })
    btn:get_style_context():add_class("sig-pill")
    btn.on_toggled = function(b)
      if state.refreshing then return end
      if not b:get_active() then return end
      for _, item in ipairs(buttons) do
        if item.btn ~= b then item.btn:set_active(false) end
      end
      defer(function() on_change(opt.value) end)
    end
    box:pack_start(btn, false, false, 0)
    buttons[#buttons + 1] = { btn = btn, value = opt.value }
  end
  for _, item in ipairs(buttons) do item.btn:set_active(item.value == current) end
  return box
end

local function basename(path)
  return tostring(path):match("([^/]+)$") or tostring(path)
end

local function canonical(path)
  local exp = WP.expand(path)
  if not exp or exp == "" then return "" end
  local ok, _, out = U.run("readlink -f " .. U.shell_quote(exp) .. " 2>/dev/null",
                           { log = "/dev/null" })
  if ok then
    local p = (out or ""):match("^%s*(.-)%s*$")
    if p ~= "" then return p end
  end
  return exp
end

local font_families_cache = {}

local function font_families(mono_only)
  local cache_key = mono_only and "mono" or "all"
  if font_families_cache[cache_key] then return font_families_cache[cache_key] end
  local cmd = mono_only and "fc-list :spacing=mono family 2>/dev/null" or "fc-list : family 2>/dev/null"
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  local seen, list = {}, {}
  for line in ((out or "") .. "\n"):gmatch("(.-)\n") do
    local fam = line:match("^([^,]+)")
    if fam then fam = fam:match("^%s*(.-)%s*$") end
    if fam and fam ~= "" and not seen[fam] then
      seen[fam] = true
      list[#list + 1] = fam
    end
  end
  if #list == 0 and mono_only then
    list = font_families(false)
  else
    table.sort(list, function(a, b) return a:lower() < b:lower() end)
  end
  font_families_cache[cache_key] = list
  return list
end

local function searchable_match(query, hay)
  query = tostring(query or ""):lower():match("^%s*(.-)%s*$")
  if query == "" then return true end
  hay = tostring(hay or ""):lower()
  for tok in query:gmatch("%S+") do
    local pos = 1
    for i = 1, #tok do
      local found = hay:find(tok:sub(i, i), pos, true)
      if not found then return false end
      pos = found + 1
    end
  end
  return true
end

local function searchable_picker(current_label, options, on_select, opts)
  opts = opts or {}
  local button = Gtk.Button()
  button:get_style_context():add_class("sig-picker")
  button:set_halign(Gtk.Align.START)
  local m = metrics()
  local font_px = (tonumber(state.theme and state.theme.font_size) or 12) * 96 / 72
  local row_h = math.floor(font_px + 2 * m.button_pad_v + 2 + 0.5)
  local picker_h = opts.height or
    math.floor(row_h * 8 + m.spacing * 7 + 2 * m.window_pad)
  local max_label_w = measure_text(current_label or "", false)
  for _, opt in ipairs(options) do
    local w = measure_text(opt.label or "", false)
    if w > max_label_w then max_label_w = w end
  end

  local btn_label = Gtk.Label({ label = current_label or "" })
  btn_label:set_xalign(0)
  btn_label:set_size_request(math.ceil(max_label_w) + 2, -1)
  btn_label:set_ellipsize(Pango.EllipsizeMode.END)
  button:add(btn_label)

  local popover = Gtk.Popover.new(button)
  popover:set_modal(true)
  popover:set_position(Gtk.PositionType.BOTTOM)
  popover:get_style_context():add_class("sig-popover")

  local box = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  box:get_style_context():add_class("sig-picker-box")
  local search = Gtk.Entry()
  search:get_style_context():add_class("sig-picker-search")
  search:set_placeholder_text(opts.placeholder or "Search…")
  box:pack_start(search, false, false, 0)

  local scrolled = Gtk.ScrolledWindow()
  scrolled:set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
  pcall(function() scrolled:set_overlay_scrolling(false) end)
  scrolled:set_min_content_height(picker_h)
  scrolled:set_max_content_height(picker_h)
  scrolled:get_style_context():add_class("sig-picker-list")
  local list = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  scrolled:add(list)
  box:pack_start(scrolled, true, true, 0)
  popover:add(box)

  local filtered = {}
  local function choose(opt)
    popover:popdown()
    btn_label:set_text(opt.label or "")
    defer(function() on_select(opt.value) end)
  end

  local function rebuild_list(text)
    for _, child in ipairs(list:get_children() or {}) do child:destroy() end
    filtered = {}
    for _, opt in ipairs(options) do
      local hay = (opt.label or "") .. " " .. (opt.detail or "") .. " " .. (opt.search or "")
      if searchable_match(text, hay) then filtered[#filtered + 1] = opt end
    end
    if #filtered == 0 then
      local empty = label("No matches", "sig-help")
      empty:set_margin_start(m.window_pad); empty:set_margin_end(m.window_pad)
      empty:set_margin_top(m.spacing); empty:set_margin_bottom(m.spacing)
      list:pack_start(empty, false, false, 0)
    else
      for _, opt in ipairs(filtered) do
        local item = Gtk.Button()
        item:get_style_context():add_class("sig-picker-item")
        item:set_halign(Gtk.Align.FILL)
        local row_box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
        local name = label(opt.label or "", nil)
        name:set_hexpand(true)
        row_box:pack_start(name, true, true, 0)
        if opt.detail and opt.detail ~= "" then
          local detail = label(opt.detail, "sig-help")
          row_box:pack_end(detail, false, false, 0)
        end
        item:add(row_box)
        item.on_clicked = function() choose(opt) end
        list:pack_start(item, false, false, 0)
      end
    end
    list:show_all()
  end

  search.on_changed = function() rebuild_list(search:get_text()) end
  search.on_key_press_event = function(_, event)
    local k = event.keyval
    if k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      if #filtered > 0 then choose(filtered[1]); return true end
    elseif k == Gdk.KEY_Escape then
      popover:popdown()
      return true
    end
    return false
  end
  popover.on_show = function()
    search:set_text("")
    rebuild_list("")
    box:show_all()
    search:grab_focus()
  end
  button.on_clicked = function()
    popover:popup()
  end
  -- Show the popover's contents, but never the popover itself until clicked.
  box:show_all()
  state.pickers = state.pickers or {}
  state.pickers[#state.pickers + 1] = { button = button, popover = popover, search = search }
  return button
end

local function font_combo(current, mono, on_select)
  local list = font_families(mono)
  local cur = current or ""
  local has = false
  for _, f in ipairs(list) do if f == cur then has = true; break end end
  if not has and cur ~= "" then table.insert(list, 1, cur) end
  local options = {}
  for _, f in ipairs(list) do options[#options + 1] = { label = f, value = f } end
  local widget = searchable_picker(cur, options, on_select, {
    placeholder = mono and "Search terminal fonts…" or "Search interface fonts…",
  })
  return widget
end

local function stepper_row(label_text, key, lower, upper, step, opts)
  opts = opts or {}
  step = step or 1
  local cur = tonumber(state.raw[key]) or lower
  local unit = opts.unit or ""
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 0 })
  box:get_style_context():add_class("sig-stepper")
  box:set_halign(Gtk.Align.START)
  local minus = Gtk.Button({ label = "−" })
  local value = Gtk.Label({ label = tostring(cur) .. unit })
  value:get_style_context():add_class("sig-step-value")
  value:set_size_request(52, -1)
  local plus = Gtk.Button({ label = "+" })
  box:pack_start(minus, false, false, 0)
  box:pack_start(value, false, false, 0)
  box:pack_start(plus, false, false, 0)
  forward_scroll(minus); forward_scroll(plus)

  local function schedule_apply(nv)
    local text = tostring(nv)
    state.scale_seq = state.scale_seq + 1
    local my = state.scale_seq
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 100, function()
      if not state.window or my ~= state.scale_seq then return false end
      change_setting(key, { [key] = text }, { rebuild = opts.rebuild == true })
      local shown_unit = unit ~= "" and unit or (opts.status_unit or "")
      set_status(label_text .. ": " .. text .. (shown_unit ~= "" and (" " .. shown_unit) or ""))
      return false
    end)
  end

  local function setv(nv)
    if state.refreshing then return end
    nv = math.max(lower, math.min(upper, math.floor(nv + 0.5)))
    if nv == cur then return end
    cur = nv
    value:set_text(tostring(cur) .. unit)
    schedule_apply(cur)
  end

  minus.on_clicked = function() setv(cur - step) end
  plus.on_clicked = function() setv(cur + step) end

  state.stepper_widgets = state.stepper_widgets or {}
  state.stepper_widgets[#state.stepper_widgets + 1] = {
    get = function() return cur end,
    step = function(dir) setv(cur + step * (dir or 1)) end,
  }
  return row(label_text, box)
end

local function color_button(hex, title, on_color)
  local cb = Gtk.ColorButton()
  local rgba = Gdk.RGBA()
  if hex and hex:match("^#%x%x%x%x%x%x$") then rgba:parse(hex) end
  cb:set_rgba(rgba)
  cb:set_use_alpha(false)
  cb:set_title(title)
  cb:set_tooltip_text(title)
  forward_scroll(cb)
  cb.on_color_set = function(b)
    if state.refreshing then return end
    local c = b:get_rgba()
    local out = string.format("#%02x%02x%02x",
      math.floor(c.red * 255 + 0.5), math.floor(c.green * 255 + 0.5),
      math.floor(c.blue * 255 + 0.5))
    defer(function()
      if not state.window then return end
      on_color(out)
    end)
  end
  return cb
end

-- ---------------------------------------------------------------------------
-- Wallpaper deck (inline in Settings, not a separate window)
-- ---------------------------------------------------------------------------

local function apply_wallpaper_path(path)
  local auto_err = nil
  local raw_mode = T.load_raw().theme_mode
  local ok = change_setting("wallpaper", { wallpaper = path }, {
    before_refresh = function()
      -- Generate the auto palette for this wallpaper even if Theme is Manual.
      local _, err = Auto.generate(T.load_raw(), nil)
      auto_err = err
    end,
  })
  if not ok then
    set_status("Failed to apply wallpaper", true)
  elseif auto_err then
    set_status("Applied " .. basename(path) .. " · auto palette error: " .. tostring(auto_err), true)
  elseif raw_mode == "manual" then
    set_status("Applied " .. basename(path) .. " · auto palette regenerated (Manual active)")
  else
    set_status("Applied " .. basename(path) .. " · theme regenerated")
  end
end

local function open_wallpaper_browser()
  local ok, Browser = pcall(require, "settings.wallpaper_browser")
  if not ok then
    set_status("Wallpaper installer unavailable: " .. tostring(Browser), true)
    return
  end
  local ok_open, err = pcall(Browser.open, {
    parent = state.window,
    on_installed = function(count)
      state.raw = T.load_raw()
      set_status("Installed " .. tostring(count) .. " wallpaper" ..
        (count == 1 and "" or "s"))
      if state.page == "appearance" then
        GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
          if state.window then schedule_rebuild() end
          return false
        end)
      end
    end,
  })
  if not ok_open then
    set_status("Could not open wallpaper installer: " .. tostring(err), true)
  end
end

local function open_wallpaper_picker()
  local dlg = Gtk.FileChooserDialog({
    title = "Add wallpaper",
    transient_for = state.window,
    action = Gtk.FileChooserAction.OPEN,
  })
  dlg:add_button("Cancel", Gtk.ResponseType.CANCEL)
  dlg:add_button("Add", Gtk.ResponseType.ACCEPT)
  dlg:set_modal(true)
  local pics = S.HOME .. "/Pictures"
  if U.exists(pics) then dlg:set_current_folder(pics) end
  local filter = Gtk.FileFilter()
  filter:set_name("Images")
  filter:add_pixbuf_formats()
  dlg:add_filter(filter)
  dlg.on_response = function(d, response)
    local filename = nil
    if response == Gtk.ResponseType.ACCEPT then filename = d:get_filename() end
    d:destroy()
    if not filename then return end
    defer(function()
      local ok_add, res = WP.add(filename)
      if not ok_add then
        set_status(tostring(res), true)
        return
      end
      apply_wallpaper_path(res)
    end)
  end
  dlg:show_all()
end

local function open_bg_picker(key, title, status_label, extra)
  -- Use the wallpaper selector app in select-only mode: pick an installed
  -- library wallpaper without previewing/applying full desktop theme changes,
  -- then plug the returned path into this setting.
  local raw = T.load_raw()
  local current = raw[key] and raw[key] ~= "" and WP.expand(raw[key])
    or raw.wallpaper
  local result_file = S.CACHE .. "/settings-wallpaper-pick.result"
  local pid_file = S.CACHE .. "/settings-wallpaper-pick.pid"
  local helper = U.which("signal-de-wallpapers") or (S.ROOT .. "/bin/signal-de-wallpapers")
  U.mkdir(S.CACHE)
  os.remove(result_file)
  os.remove(pid_file)
  local cmd = U.shell_quote(helper) .. " --select-only" ..
    (current and current ~= "" and (" --current " .. U.shell_quote(current)) or "") ..
    " --result-file " .. U.shell_quote(result_file) ..
    " --pid-file " .. U.shell_quote(pid_file)
  -- Keep Settings alive while the separate selector window has focus.
  state.external_picker = true
  U.spawn_detached(cmd)

  local function finish_pick(filename)
    os.remove(result_file)
    os.remove(pid_file)
    if not filename or filename == "" then
      state.external_picker = false
      return
    end
    if not WP.is_image(filename) then
      state.external_picker = false
      set_status(status_label .. " must be an image file", true)
      return
    end
    local updates = { [key] = canonical(filename) or filename }
    for k, v in pairs(extra or {}) do updates[k] = v end
    local id = key == "login_wallpaper" and "lock_wallpaper" or key
    if change_setting(id, updates, { rebuild = true }) then
      set_status(status_label .. " updated: " .. basename(filename))
    end
    state.external_picker = false
  end

  local started = GLib.get_monotonic_time()
  local pending_result = nil
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 80, function()
    if not state.window then
      state.external_picker = false
      os.remove(result_file)
      os.remove(pid_file)
      return false
    end
    if pending_result == nil and U.exists(result_file) then
      local text = U.read(result_file) or ""
      pending_result = U.trim(text:match("^[^\n]*") or "")
    end
    local pid = tonumber(U.read(pid_file) or "")
    local alive = pid and U.exists("/proc/" .. tostring(pid))
    if pending_result ~= nil then
      -- The selector writes the result just before its process exits; keep
      -- protecting Settings from focus-out auto-close until it is gone.
      if not pid or not alive then
        finish_pick(pending_result)
        return false
      end
      return true
    end
    if pid and not alive then
      finish_pick(nil)
      return false
    end
    if not pid and (GLib.get_monotonic_time() - started) / 1000000 > 5 then
      finish_pick(nil)
      return false
    end
    return true
  end)
end

local WALLPAPER_MODES = { "fill", "fit", "stretch", "center", "tile" }

local function wallpaper_mode_label(m)
  return tostring(m or ""):sub(1, 1):upper() .. tostring(m or ""):sub(2)
end

local function wallpaper_preview_dims()
  local scr = Gdk.Screen.get_default()
  local scr_w, scr_h = scr:get_width(), scr:get_height()
  local prev_w = 300
  local prev_h = math.max(150, math.floor(prev_w * scr_h / scr_w + 0.5))
  return prev_w, prev_h, scr_w
end

local function make_wallpaper_preview(path, mode)
  local prev_w, prev_h, scr_w = wallpaper_preview_dims()
  local t = state.theme
  local thumb = nil
  if path and U.exists(path) then
    thumb = WP.thumbnail_card(path, prev_w, prev_h, mode or "fill",
      t.bg or "#121315", scr_w)
  end
  local pb = nil
  if thumb then
    local ok_pb, res_pb = pcall(GdkPixbuf.Pixbuf.new_from_file, thumb)
    if ok_pb then pb = res_pb end
  end
  local preview = Gtk.DrawingArea({ width_request = prev_w, height_request = prev_h })
  preview:set_halign(Gtk.Align.START)
  preview:set_valign(Gtk.Align.FILL)
  preview.on_draw = function(_, cr)
    local w, h = preview:get_allocated_width(), preview:get_allocated_height()
    local t = state.theme
    local cr_radius = tonumber(t.corner_radius) or 5
    local r, g, b = Auto.hex_to_rgb(t.surface_alt)
    cr:new_path()
    rounded_rect(cr, 0, 0, w, h, cr_radius)
    cr:set_source_rgb(r, g, b)
    cr:fill()
    cr:save()
    cr:new_path()
    rounded_rect(cr, 0, 0, w, h, cr_radius)
    cr:clip()
    if pb then
      local pw, ph = pb:get_width(), pb:get_height()
      local sc = math.max(w / pw, h / ph)
      local dw, dh = pw * sc, ph * sc
      cr:translate((w - dw) / 2, (h - dh) / 2)
      cr:scale(sc, sc)
      Gdk.cairo_set_source_pixbuf(cr, pb, 0, 0)
      cr:paint()
    end
    cr:restore()
    local br, bg, bb = Auto.hex_to_rgb(t.border)
    cr:new_path()
    rounded_rect(cr, 0.5, 0.5, w - 1, h - 1, cr_radius)
    cr:set_source_rgb(br, bg, bb)
    cr:set_line_width(1)
    cr:stroke()
    return true
  end
  return preview
end

local function make_wallpaper_mode_combo(current, on_change, sensitive)
  local combo = Gtk.ComboBoxText()
  combo:set_halign(Gtk.Align.START)
  local cur_idx = 1
  for i, m in ipairs(WALLPAPER_MODES) do
    combo:append_text(wallpaper_mode_label(m))
    if m == current then cur_idx = i end
  end
  if not current then cur_idx = 1 end
  combo:set_active(cur_idx - 1)
  combo:set_sensitive(sensitive ~= false)
  combo:set_opacity(sensitive == false and 0.45 or 1)
  combo.on_changed = function(c)
    if state.refreshing then return end
    local text = c:get_active_text()
    local val = text and text:lower() or nil
    if val and on_change then defer(function() on_change(val) end) end
  end
  forward_scroll(combo)
  return combo
end

local function make_desktop_placeholder()
  local prev_w, prev_h = wallpaper_preview_dims()
  local overlay = Gtk.Overlay({ width_request = prev_w, height_request = prev_h })
  overlay:set_halign(Gtk.Align.START)
  local area = Gtk.DrawingArea()
  area:set_hexpand(true)
  area:set_vexpand(true)
  area.on_draw = function(_, cr)
    local w, h = area:get_allocated_width(), area:get_allocated_height()
    local t = state.theme
    local cr_radius = tonumber(t.corner_radius) or 5
    local r, g, b = Auto.hex_to_rgb(t.surface_alt)
    cr:new_path()
    rounded_rect(cr, 0, 0, w, h, cr_radius)
    cr:set_source_rgba(r, g, b, 0.45)
    cr:fill()
    local br, bg, bb = Auto.hex_to_rgb(t.border)
    cr:new_path()
    rounded_rect(cr, 0.5, 0.5, w - 1, h - 1, cr_radius)
    cr:set_source_rgb(br, bg, bb)
    cr:set_line_width(1)
    cr:stroke()
    return true
  end
  overlay:add(area)
  local text = label("See desktop", "sig-help")
  text:set_halign(Gtk.Align.CENTER)
  text:set_valign(Gtk.Align.CENTER)
  overlay:add_overlay(text)
  return overlay
end

local function wallpaper_preview_row(path, mode, button_label, on_click, enabled,
                                    extra_buttons)
  local box = Gtk.Box({
    orientation = Gtk.Orientation.HORIZONTAL,
    spacing = metrics().spacing,
  })
  box:set_halign(Gtk.Align.START)
  box:set_valign(Gtk.Align.START)
  box:pack_start(enabled == false and make_desktop_placeholder() or make_wallpaper_preview(path, mode),
    false, false, 0)
  local btn = styled_button(button_label, nil, function() defer(on_click) end,
    { valign = Gtk.Align.CENTER })
  btn:set_sensitive(enabled ~= false)
  btn:set_opacity(enabled == false and 0.45 or 1)
  box:pack_start(btn, false, false, 0)
  for _, extra in ipairs(extra_buttons or {}) do
    local extra_btn = styled_button(extra.label, extra.classes,
      function() defer(extra.on_click) end, { valign = Gtk.Align.CENTER })
    box:pack_start(extra_btn, false, false, 0)
  end
  return box
end

local function make_toggle_switch(active, on_change)
  local theme = state.theme
  local spacing = tonumber(theme.spacing) or 10
  local font_px = (tonumber(theme.font_size) or 12) * 96 / 72
  local sw_h = math.max(18, math.floor(font_px * 1.55 + 0.5))
  local sw_w = math.max(34, math.floor(sw_h * 1.85))
  local on = active == true
  local hover = false
  local area = Gtk.DrawingArea({ width_request = sw_w, height_request = sw_h })
  area:get_style_context():add_class("sig-toggle")
  area:set_halign(Gtk.Align.START)
  area:set_valign(Gtk.Align.CENTER)
  area:set_can_focus(true)
  pcall(function() area:add_events(Gdk.EventMask.BUTTON_PRESS_MASK) end)
  pcall(function() area:add_events(Gdk.EventMask.POINTER_MOTION_MASK) end)
  pcall(function() area:add_events(Gdk.EventMask.LEAVE_NOTIFY_MASK) end)
  pcall(function() area:add_events(Gdk.EventMask.KEY_PRESS_MASK) end)
  area.on_draw = function(_, cr)
    local t = state.theme
    local w = area:get_allocated_width()
    local h = area:get_allocated_height()
    local r, g, b = Auto.hex_to_rgb(((on or hover) and t.accent) or t.surface_alt)
    cr:new_path()
    rounded_rect(cr, 0, 0, w, h, h / 2)
    cr:set_source_rgb(r, g, b)
    cr:fill_preserve()
    cr:set_line_width(1)
    local br, bg, bb = Auto.hex_to_rgb((on or hover) and t.accent or t.border)
    cr:set_source_rgb(br, bg, bb)
    cr:stroke()
    local knob_r = math.max(3, h / 2 - math.max(2, math.floor(spacing / 5 + 0.5)))
    local knob_x = on and (w - h / 2) or (h / 2)
    local kr, kg, kb = Auto.hex_to_rgb(on and t.accent_fg or t.muted)
    cr:new_path()
    cr:arc(knob_x, h / 2, knob_r, 0, 2 * math.pi)
    cr:set_source_rgb(kr, kg, kb)
    cr:fill()
    return true
  end
  local function set_on(next)
    on = next
    area:queue_draw()
    defer(function() on_change(on) end)
  end
  area.on_button_press_event = function()
    set_on(not on)
    return true
  end
  area.on_key_press_event = function(_, event)
    local k = event.keyval
    if k == Gdk.KEY_space or k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      set_on(not on)
      return true
    end
    return false
  end
  area.on_motion_notify_event = function()
    if not hover then hover = true; area:queue_draw() end
    return false
  end
  area.on_leave_notify_event = function()
    if hover then hover = false; area:queue_draw() end
    return false
  end
  return area
end

local function toggle_row(label_text, active, on_change)
  return row(label_text, make_toggle_switch(active, on_change))
end

local function format_integer(n)
  return string.format("%d", math.floor((tonumber(n) or 0) + 0.5))
end

local function format_timeout(seconds)
  seconds = math.max(0, math.floor((tonumber(seconds) or 0) + 0.5))
  if seconds == 0 then return "Off" end
  if seconds % 3600 == 0 then
    local n = seconds / 3600
    return format_integer(n) .. " hour" .. (n == 1 and "" or "s")
  end
  if seconds % 60 == 0 then
    local n = seconds / 60
    return format_integer(n) .. " minute" .. (n == 1 and "" or "s")
  end
  return format_integer(seconds) .. " second" .. (seconds == 1 and "" or "s")
end

local function format_fade_ms(ms)
  ms = math.max(0, math.floor((tonumber(ms) or 0) + 0.5))
  if ms == 0 then return "Off" end
  if ms % 1000 == 0 then
    local n = ms / 1000
    return format_integer(n) .. " second" .. (n == 1 and "" or "s")
  end
  local text = string.format("%.2f", ms / 1000):gsub("0+$", ""):gsub("%.$", "")
  return text .. " seconds"
end

local function setting_row(label_text, options, current_label, on_select, opts)
  opts = opts or {}
  local picker = searchable_picker(current_label, options, on_select, {
    placeholder = opts.placeholder or "Search…",
    height = opts.height or 190,
  })
  return row(label_text, picker)
end

local function option_label(options, value)
  value = tostring(value)
  for _, opt in ipairs(options) do
    if tostring(opt.value) == value then return opt.label end
  end
  return value
end

local function duration_picker_row(label_text, key, choices, format_fn, opts)
  opts = opts or {}
  local cur = tonumber(state.raw[key]) or 0
  local seen, options = {}, {}
  for _, value in ipairs(choices) do
    if not seen[value] then
      seen[value] = true
      local label = format_fn(value)
      options[#options + 1] = {
        label = label,
        value = value,
        search = label .. " timeout idle",
      }
    end
  end
  if not seen[cur] then
    local label = format_fn(cur)
    options[#options + 1] = {
      label = label,
      value = cur,
      search = label .. " timeout idle",
    }
    table.sort(options, function(a, b) return a.value < b.value end)
  end
  return setting_row(label_text, options, format_fn(cur), function(val)
    if state.refreshing then return end
    if tonumber(T.load_raw()[key]) == val then return end
    local result = change_setting(key, { [key] = tostring(val) })
    local suffix = result == false and " (idle service update failed)" or ""
    set_status(label_text .. ": " .. format_fn(val) .. suffix)
  end, {
    placeholder = "Search durations…",
    height = 190,
  })
end

local function timeout_picker_row(label_text, key, choices)
  return duration_picker_row(label_text, key, choices, format_timeout, {
    restart_idle = true,
  })
end

local IDLE_TIMEOUT_CHOICES = {
  0, 60, 120, 300, 600, 900, 1800, 2700, 3600, 5400, 7200,
}

local function build_wallpaper_deck(parent)
  local entries = WP.list(state.raw.wallpaper)
  local cards = { { kind = "add" } }
  for _, p in ipairs(entries) do
    cards[#cards + 1] = { kind = "wallpaper", path = p }
  end
  local cur = canonical(state.raw.wallpaper)
  local index = 1
  for i = 2, #cards do
    if cards[i].path == cur then index = i; break end
  end

  local area = Gtk.EventBox()
  area:set_can_focus(true)
  area:get_style_context():add_class("wp-deck")
  area:set_halign(Gtk.Align.CENTER)
  local fixed = Gtk.Fixed({ width_request = 640, height_request = 212 })
  area:add(fixed)
  local deck = { cards = cards, index = index, fixed = fixed, area = area }
  state.wp_deck = deck
  forward_scroll(area)

  local function render()
    for _, ch in ipairs(fixed:get_children() or {}) do ch:destroy() end
    local n = #deck.cards
    if n == 0 then return end
    deck.index = ((deck.index - 1) % n) + 1

    local function make_card(card, card_idx, is_center)
      local w, h = is_center and 300 or 196, is_center and 184 or 122
      local btn = Gtk.Button()
      local sc = btn:get_style_context()
      sc:add_class("wp-card")
      if is_center then sc:add_class("wp-selected") end
      if card.kind == "add" then sc:add_class("wp-add") end
      btn:set_size_request(w, h)
      btn:set_can_focus(false)
      local dm = metrics()
      local content = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = dm.spacing })
      content:set_margin_start(dm.window_pad); content:set_margin_end(dm.window_pad)
      content:set_margin_top(dm.window_pad); content:set_margin_bottom(dm.window_pad)
      if card.kind == "add" then
        local plus = label("+", "wp-add-plus")
        plus:set_xalign(0.5); plus:set_yalign(0.5); plus:set_vexpand(true)
        content:pack_start(plus, true, true, 0)
        if is_center then
          local name = label("Add wallpaper", "wp-name")
          name:set_xalign(0.5)
          content:pack_start(name, false, false, 0)
        end
      else
        local thumb = WP.thumbnail(card.path)
        if thumb then
          local tw, th = is_center and 286 or 182, is_center and 148 or 88
          local okp, pb = pcall(function()
            return GdkPixbuf.Pixbuf.new_from_file_at_scale(thumb, tw, th, false)
          end)
          if okp and pb then
            local img = Gtk.Image({ pixbuf = pb })
            if not is_center then img:set_opacity(0.58) end
            content:pack_start(img, false, false, 0)
          end
        end
        if is_center then
          local name = label(U.truncate(basename(card.path), 36), "wp-name")
          name:set_xalign(0.5)
          content:pack_start(name, false, false, 0)
        end
      end
      btn:add(content)
      btn:set_tooltip_text(card.kind == "add" and "Add a local wallpaper file" or card.path)
      btn.on_clicked = function()
        defer(function()
          if state.wp_deck ~= deck then return end
          area:grab_focus()
          if card.kind == "add" then
            open_wallpaper_picker()
          else
            deck.index = card_idx
            apply_wallpaper_path(card.path)
          end
        end)
      end
      forward_scroll(btn)
      return btn
    end

    local prev_idx, next_idx
    if n == 2 then
      if deck.index == 1 then next_idx = 2 else prev_idx = 1 end
    elseif n > 2 then
      prev_idx = ((deck.index - 2) % n) + 1
      next_idx = (deck.index % n) + 1
    end
    if prev_idx and prev_idx ~= deck.index then
      fixed:put(make_card(deck.cards[prev_idx], prev_idx, false), 28, 46)
    end
    if next_idx and next_idx ~= deck.index and next_idx ~= prev_idx then
      fixed:put(make_card(deck.cards[next_idx], next_idx, false), 416, 46)
    end
    fixed:put(make_card(deck.cards[deck.index], deck.index, true), 170, 14)
    fixed:show_all()
  end

  local function handle_key(k)
    local n = #deck.cards
    if k == Gdk.KEY_Left or k == Gdk.KEY_Up then
      defer(function()
        if state.wp_deck ~= deck then return end
        deck.index = ((deck.index - 2) % n) + 1
        render()
      end)
      return true
    elseif k == Gdk.KEY_Right or k == Gdk.KEY_Down then
      defer(function()
        if state.wp_deck ~= deck then return end
        deck.index = (deck.index % n) + 1
        render()
      end)
      return true
    elseif k == Gdk.KEY_Return or k == Gdk.KEY_KP_Enter then
      local selected = deck.cards[deck.index]
      defer(function()
        if state.wp_deck ~= deck then return end
        if selected.kind == "add" then
          open_wallpaper_picker()
        else
          apply_wallpaper_path(selected.path)
        end
      end)
      return true
    end
    return false
  end
  deck.handle_key = handle_key
  area.on_key_press_event = function(_, event)
    return handle_key(event.keyval)
  end
  area.on_button_press_event = function(widget)
    widget:grab_focus()
    return false
  end

  render()
  parent:pack_start(area, false, false, 0)
  return area
end

-- ---------------------------------------------------------------------------
-- UI rebuild
-- ---------------------------------------------------------------------------

local function draw_prompt_preview(cr, style_id, theme, width, height, selected)
  local t = theme
  local r = math.max(0, tonumber(t.corner_radius) or 5)
  UIKit.rounded_rect(cr, 0.5, 0.5, width - 1, height - 1, r)
  UIKit.set_color(cr, t.bg or "#000000")
  cr:fill_preserve()
  UIKit.set_color(cr, selected and (t.accent or "#ffffff") or (t.border or "#888888"))
  cr:set_line_width(selected and 2 or 1)
  cr:stroke()

  local style = ShellPrompt.style(style_id)
  local title_desc = UIKit.make_desc(t.font or "Sans", math.max(8, (tonumber(t.font_size) or 12) * 0.9), true)
  local title_layout = UIKit.layout_text(cr, style.label, title_desc, width - 24)
  UIKit.draw_text(cr, title_layout, 12, 8, selected and (t.accent or t.fg) or (t.muted or t.fg))
  local _, title_h = title_layout:get_pixel_size()

  local mono_family = t.mono_font or t.font or "Monospace"
  local mono_pt = math.max(7, (tonumber(t.mono_size) or 12) * 0.82)
  local normal = UIKit.make_desc(mono_family, mono_pt, false)
  local bold = UIKit.make_desc(mono_family, mono_pt, true)
  local line_h = math.max(14, math.floor(mono_pt * 96 / 72 * 1.35 + 0.5))
  local y = 8 + title_h + 8
  for _, line in ipairs(ShellPrompt.preview(style_id, t)) do
    local x = 12
    for _, segment in ipairs(line) do
      local layout = UIKit.layout_text(cr, segment.text, segment.bold and bold or normal)
      local sw, sh = layout:get_pixel_size()
      if segment.bg then
        UIKit.rounded_rect(cr, x, y - 1, sw, sh + 2, math.min(4, r))
        UIKit.set_color(cr, segment.bg)
        cr:fill()
      end
      UIKit.draw_text(cr, layout, x, y, segment.fg or t.fg or "#ffffff")
      x = x + sw
    end
    y = y + line_h
  end
end

local function prompt_preview_grid(theme, current, on_select)
  local m = metrics()
  local grid = Gtk.Grid({
    column_spacing = m.spacing,
    row_spacing = m.spacing,
    column_homogeneous = true,
    row_homogeneous = false,
  })
  grid:set_hexpand(true)
  local styles = {}
  for _, style in ipairs(ShellPrompt.STYLES) do styles[#styles + 1] = style end
  if current == "custom" then styles[#styles + 1] = ShellPrompt.CUSTOM end
  local current_id = current
  local tiles = {}
  for index, style in ipairs(styles) do
    local area = Gtk.DrawingArea()
    area:set_size_request(220, 96)
    area:set_hexpand(true)
    area:set_valign(Gtk.Align.FILL)
    area.on_draw = function(widget, cr)
      draw_prompt_preview(cr, style.id, theme,
        widget:get_allocated_width(), widget:get_allocated_height(),
        style.id == current_id)
      return true
    end
    local tile = Gtk.Button()
    tile:set_relief(Gtk.ReliefStyle.NONE)
    tile:get_style_context():add_class("sig-prompt")
    tile:set_hexpand(true)
    tile:set_tooltip_text(style.detail)
    tile:add(area)
    tile.on_clicked = function()
      if style.id ~= current_id then
        current_id = style.id
        for _, entry in ipairs(tiles) do entry.area:queue_draw() end
        defer(function() on_select(style.id) end)
      end
    end
    tiles[#tiles + 1] = { area = area, style = style }
    grid:attach(tile, (index - 1) % 2, math.floor((index - 1) / 2), 1, 1)
  end
  return grid
end

local function build_appearance(box)
  local raw, t = state.raw, state.theme

  local manual_cards = {}
  -- Color Mode card
  local mode_card = card(box, "Appearance")
  mode_card:pack_start(row("Mode", pill_group({
    { label = "Auto", value = "auto" },
    { label = "Dark", value = "dark" },
    { label = "Light", value = "light" },
  }, raw.appearance, function(value)
    change_setting("appearance", { appearance = value })
    local resolved = state.theme and state.theme.appearance or value
    local label = value == "auto"
      and ("Auto (" .. resolved:sub(1, 1):upper() .. resolved:sub(2) .. ")")
      or (value:sub(1, 1):upper() .. value:sub(2))
    set_status("Appearance: " .. label ..
      (raw.theme_mode == "auto" and " — auto palette regenerated" or " — GTK preference updated"))
  end)), false, false, 0)

  -- Icon theme card: all built-in options are listed; missing ones install
  -- through the background helper, then become the selected theme.
  local icon_card = card(box, "Icons")
  local icon_options, icon_seen, icon_labels = {}, {}, {}
  local icon_option_entries = IconThemes.options()
  local function icon_option_label(value)
    if icon_labels[value] then return icon_labels[value] end
    for _, opt in ipairs(icon_option_entries) do
      if opt.value == value then return opt.label end
    end
    return value
  end
  local function add_icon_option(value)
    if not value or icon_seen[value] then return end
    icon_seen[value] = true
    local label_text = icon_option_label(value)
    icon_options[#icon_options + 1] = {
      label = label_text,
      value = value,
      detail = IconThemes.available(value) and "Installed" or "Install",
      search = value .. " icon theme",
    }
  end
  for _, opt in ipairs(icon_option_entries) do
    icon_labels[opt.value] = opt.label
    add_icon_option(opt.value)
  end
  local icon_current = raw.icon_theme or "signal"
  local legacy = {
    ["auto"] = true, papirus = true, tela = true,
    ["tela-circle"] = true, tela_circle = true,
    ["candy-icons"] = true, candy = true, ["signal-candy"] = true,
  }
  if legacy[icon_current] then icon_current = "signal" end
  add_icon_option(icon_current)

  local function select_icon_theme(value)
    if state.icon_job then
      set_status("Installing " .. state.icon_job.label .. " icon theme…", true)
      schedule_rebuild()
      return
    end
    local label_text = icon_option_label(value)
    if IconThemes.available(value) then
      change_setting("icon_theme", { icon_theme = value })
      set_status("Icons: " .. label_text)
      return
    end
    U.mkdir(S.LOGS)
    local log = S.LOGS .. "/icon-theme-install.log"
    local status = S.LOGS .. "/icon-theme-install.status"
    local cmd = U.shell_quote(S.ROOT .. "/bin/signal-de-icon-themes") ..
      " --install " .. U.shell_quote(value)
    U.spawn(cmd, log, status)
    state.icon_job = {
      value = value, label = label_text, log = log, status = status,
    }
    set_status("Installing " .. label_text .. " icon theme…")
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 180, function()
      if not state.window then return false end
      local job = state.icon_job
      if not job then return false end
      if not U.exists(job.status) then return true end
      local code = tonumber((U.read(job.status) or "1"):match("%d+")) or 1
      local log_text = U.read(job.log) or ""
      os.remove(job.status)
      state.icon_job = nil
      if code == 0 and IconThemes.available(job.value) then
        change_setting("icon_theme", { icon_theme = job.value })
        set_status("Icons: " .. job.label .. " installed")
      else
        set_status("Could not install " .. job.label .. ": " ..
          U.log_error_line(log_text, code, "install failed"), true)
        schedule_rebuild()
      end
      return false
    end)
  end

  icon_card:pack_start(row("Set", searchable_picker(
    icon_option_label(icon_current), icon_options, select_icon_theme, {
      placeholder = "Search icon themes…",
      height = 180,
    })), false, false, 0)


  -- Colors card (Theme page)
  local theme_card = card(box, "Colors")
  theme_card:pack_start(row("Source", pill_group({
    { label = "Auto", value = "auto" },
    { label = "Manual", value = "manual" },
  }, raw.theme_mode, function(value)
    local base = state.original_raw or {}
    if value == "manual" then
      local vals = { theme_mode = "manual" }
      vals.name = (base.theme_mode == "manual" and base.name) or "custom"
      if base.theme_mode == "manual" then
        for _, key in ipairs(T.COLOR_VARS) do
          if base[key] ~= nil then vals[key] = base[key] end
        end
      else
        for _, key in ipairs(T.COLOR_VARS) do vals[key] = t[key] end
      end
      change_setting("theme_mode", vals)
      set_status("Palette: Manual — pick any color below")
    else
      local vals = { theme_mode = "auto", name = "auto" }
      for _, key in ipairs(T.COLOR_VARS) do
        if base[key] ~= nil then vals[key] = base[key] end
      end
      change_setting("theme_mode", vals)
      set_status("Palette: Auto — derived from " .. tostring(raw.wallpaper))
    end
  end)), false, false, 0)

  if raw.theme_mode == "auto" then
    local variant_labels = {
      default = "Default", inverted = "Inverted", complementary = "Complementary",
    }
    theme_card:pack_start(row("Variant", pill_group({
      { label = "Default", value = "default" },
      { label = "Inverted", value = "inverted" },
      { label = "Complementary", value = "complementary" },
    }, raw.palette_variant or "default", function(value)
      change_setting("palette_variant", { palette_variant = value })
      set_status("Palette variant: " .. (variant_labels[value] or value))
    end)), false, false, 0)
    if t.auto_error then
      theme_card:pack_start(info_row("Auto theme error", tostring(t.auto_error), "sig-status sig-error"), false, false, 0)
    end
    local strip = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = metrics().spacing })
    for _, key in ipairs({ "bg", "surface", "surface_alt", "fg", "muted", "border", "accent", "urgent" }) do
      strip:pack_start(make_swatch(t[key], 18, 14), false, false, 0)
    end
    for i = 0, 15 do
      strip:pack_start(make_swatch(t["ansi" .. i], 12, 14), false, false, 0)
    end
    theme_card:pack_start(row("Palette", strip), false, false, 0)
  else
    local core = card(box, "Core")
    manual_cards[#manual_cards + 1] = core
    local cm = metrics()
    local grid = Gtk.Grid({ column_spacing = cm.spacing, row_spacing = cm.spacing })
    local idx = 0
    for _, info in ipairs(T.COLOR_INFO) do
      if info.group == "core" then
        local hex = t[info.key]
        local cell = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = cm.spacing })
        local l = label(info.label, "sig-label"); l:set_size_request(100, -1)
        cell:pack_start(l, false, false, 0)
        cell:pack_start(make_swatch(hex, 18, 14), false, false, 0)
        local hl = label(hex, "sig-value"); hl:set_size_request(68, -1)
        cell:pack_start(hl, false, false, 0)
        local cb = color_button(hex, info.label, function(out)
          hl:set_text(out)
          local updates = { [info.key] = out }
          if info.key == "accent" then
            local base = state.original_raw or {}
            local appearance = (state.theme and state.theme.appearance)
              or (state.raw and state.raw.appearance) or "dark"
            if base.accent and tostring(base.accent):lower() == out:lower()
                and base.accent_fg then
              updates.accent_fg = base.accent_fg
            else
              updates.accent_fg = T.accent_foreground(out, appearance)
            end
          end
          change_setting("color:" .. info.key, updates)
          set_status(info.label .. " set to " .. out)
        end)
        cell:pack_end(cb, false, false, 0)
        grid:attach(cell, idx % 2, math.floor(idx / 2), 1, 1)
        idx = idx + 1
      end
    end
    core:pack_start(grid, false, false, 0)
  end

  if raw.theme_mode == "manual" then
    local ansi = card(box, "Terminal")
    manual_cards[#manual_cards + 1] = ansi
    local am = metrics()
    local grid = Gtk.Grid({ column_spacing = am.spacing, row_spacing = am.spacing })
    local idx = 0
    for _, info in ipairs(T.COLOR_INFO) do
      if info.group == "ansi" then
        local hex = t[info.key]
        local cell = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = am.spacing })
        local cb = color_button(hex, info.label .. " " .. hex, function(out)
          cb:set_tooltip_text(info.label .. " " .. out)
          change_setting("color:" .. info.key, { [info.key] = out })
          set_status(info.label .. " set to " .. out)
        end)
        cb:set_size_request(42, 28)
        local name = label((info.label:gsub("^ANSI%s+", "")), "sig-help")
        name:set_xalign(0.5)
        cell:pack_start(cb, false, false, 0)
        cell:pack_start(name, false, false, 0)
        grid:attach(cell, idx % 8, math.floor(idx / 8), 1, 1)
        idx = idx + 1
      end
    end
    ansi:pack_start(grid, false, false, 0)
  end

  -- Fonts card
  local fonts = card(box, "Fonts")
  fonts:pack_start(row("Interface", font_combo(raw.font, false, function(val)
    change_setting("font", { font = val })
    set_status("Interface font: " .. val)
  end)), false, false, 0)
  fonts:pack_start(row("Terminal", font_combo(raw.mono_font, true, function(val)
    change_setting("mono_font", { mono_font = val })
    set_status("Terminal font: " .. val .. " (open Alacritty windows update live)")
  end)), false, false, 0)
  fonts:pack_start(stepper_row("Interface size", "font_size", 8, 24, 1, {
    css = true, status_unit = "pt",
  }), false, false, 0)
  fonts:pack_start(stepper_row("Terminal size", "mono_size", 6, 24, 1, {
    skip_waybar = true, skip_mako = true, status_unit = "pt",
  }), false, false, 0)

  local style_card = card(box, "Style")
  style_card:pack_start(stepper_row("Rounding", "corner_radius", 0, 24, 1, { css = true, unit = "px" }), false, false, 0)
  style_card:pack_start(stepper_row("Spacing", "spacing", 0, 48, 1, { unit = "px" }), false, false, 0)
  style_card:pack_start(stepper_row("Padding", "padding", 0, 40, 1, { unit = "px" }), false, false, 0)

  -- Prompt card (Starship prompt style; generated ~/.config/starship.toml).
  -- Preview tiles are the selection control; a user-managed config shows as
  -- Custom without being overwritten until a Signal preset is chosen.
  local prompt_card = nil
  if ShellPrompt.installed() then
    prompt_card = card(box, "Prompt")
    local detected = ShellPrompt.detect_style()
    local committed_prompt_style = detected or "custom"
    local current_prompt_style = committed_prompt_style
    -- While a prompt change is pending in this window, the generated
    -- starship.toml still reflects the old style until apply-on-close; show
    -- the pending selection so the tile border updates immediately.
    if state.pending_changes and state.pending_changes.prompt_style
        and state.raw and state.raw.prompt_style then
      local wanted = tostring(state.raw.prompt_style)
      if ShellPrompt.style(wanted).id == wanted then
        current_prompt_style = wanted
      end
    end
    local function select_prompt_style(val)
      if state.refreshing then return end
      val = tostring(val)
      local orig = state.original_raw and state.original_raw.prompt_style
      local target
      if val == committed_prompt_style then
        -- Selecting the committed style again undoes the pending change.
        target = orig
        if not target and val ~= "custom" then target = val end
      else
        ShellPrompt.force_next_render()
        target = val
      end
      if target then
        -- No page rebuild: the clicked tile updates its border immediately and
        -- the change stays pending until Apply Now or closing the window.
        change_setting("prompt_style", { prompt_style = target })
      end
      set_status("Prompt: " .. ShellPrompt.style(val).label)
    end
    local prompt_grid = prompt_preview_grid(t, current_prompt_style,
      select_prompt_style)
    prompt_card:pack_start(prompt_grid, false, false, 0)
    if os.getenv("SIGNAL_SETTINGS_SMOKE_PROMPT_UI") == "1" then
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 20, function()
        local children = prompt_grid:get_children() or {}
        local all_buttons = #children > 0
        for _, child in ipairs(children) do
          if not child:get_style_context():has_class("sig-prompt") then
            all_buttons = false
          end
        end
        io.stdout:write("smoke-prompt-ui: buttons=" .. tostring(all_buttons) ..
          " count=" .. tostring(#children) .. "\n")
        io.stdout:flush()
        return false
      end)
    end
  end

  -- Wallpaper card (clean preview + button rows).
  local wp_path = WP.expand(raw.wallpaper)
  local desktop_card = card(box, "Wallpaper")
  desktop_card:pack_start(row("Preview", wallpaper_preview_row(
    wp_path, raw.wallpaper_mode or "fill",
    "Choose", launch_wallpapers, true, {
      { label = "Install", on_click = open_wallpaper_browser },
    })), false, false, 0)
  desktop_card:pack_start(row("Scaling", make_wallpaper_mode_combo(
    raw.wallpaper_mode or "fill", function(val)
      if val == T.load_raw().wallpaper_mode then return end
      change_setting("wallpaper_mode", { wallpaper_mode = val })
      set_status("Wallpaper scaling: " .. wallpaper_mode_label(val))
    end, true)), false, false, 0)

  -- Theme page card order: Color Mode, Colors (and manual colours), Style,
  -- Wallpaper, Icon Theme, Fonts, Prompt. Login/lock wallpaper lives in
  -- Settings -> Lockscreen.
  local order = { mode_card, theme_card }
  for _, b in ipairs(manual_cards) do order[#order + 1] = b end
  order[#order + 1] = style_card
  order[#order + 1] = desktop_card
  order[#order + 1] = icon_card
  order[#order + 1] = fonts
  if prompt_card then order[#order + 1] = prompt_card end
  for idx, body in ipairs(order) do
    local widget = body and body:get_parent()
    if widget and widget:get_parent() == box then
      box:reorder_child(widget, idx - 1)
    end
  end
end

local function build_lockscreen(box)
  local raw = state.raw

  local login_card = card(box, "Wallpaper")
  local use_desktop = tostring(raw.login_use_desktop or "1") ~= "0"
  local login_path, login_mode = LoginBg.effective(raw)
  local function set_login_use_desktop(active)
    local raw_now = T.load_raw()
    local updates = { login_use_desktop = active and "1" or "0" }
    if not active then
      if not raw_now.login_wallpaper or raw_now.login_wallpaper == "" then
        updates.login_wallpaper = raw_now.wallpaper
      end
      if not raw_now.login_wallpaper_mode or raw_now.login_wallpaper_mode == "" then
        updates.login_wallpaper_mode = raw_now.wallpaper_mode or "fill"
      end
    else
      local base = state.original_raw or {}
      if tostring(base.login_use_desktop or "1") ~= "0" then
        if base.login_wallpaper ~= nil then updates.login_wallpaper = base.login_wallpaper end
        if base.login_wallpaper_mode ~= nil then
          updates.login_wallpaper_mode = base.login_wallpaper_mode
        end
      end
    end
    change_setting("lock_wallpaper", updates, { rebuild = true })
    set_status("Wallpaper: " .. (active and "matching desktop" or "custom"))
  end

  login_card:pack_start(toggle_row("Use desktop", use_desktop, function(active)
    if state.refreshing then return end
    set_login_use_desktop(active)
  end), false, false, 0)
  if not use_desktop then
    login_card:pack_start(row("Preview", wallpaper_preview_row(
      login_path, login_mode,
      "Choose", function()
        local raw_now = T.load_raw()
        local extra = { login_use_desktop = "0" }
        if not raw_now.login_wallpaper_mode or raw_now.login_wallpaper_mode == "" then
          extra.login_wallpaper_mode = raw_now.wallpaper_mode or "fill"
        end
        open_bg_picker("login_wallpaper", "Choose login wallpaper",
          "Login wallpaper", extra)
      end, true)), false, false, 0)
    login_card:pack_start(row("Scaling", make_wallpaper_mode_combo(login_mode, function(val)
      local raw_now = T.load_raw()
      if (raw_now.login_wallpaper_mode or "fill") == val then return end
      change_setting("lock_wallpaper", { login_wallpaper_mode = val }, { rebuild = true })
      set_status("Wallpaper scaling: " .. wallpaper_mode_label(val))
    end, true)), false, false, 0)
  end

  local lock_card = card(box, "Automation")
  lock_card:pack_start(timeout_picker_row("Lock after", "lock_timeout",
    IDLE_TIMEOUT_CHOICES), false, false, 0)
  lock_card:pack_start(duration_picker_row("Fade", "lock_fade_ms",
    { 0, 1000, 2000, 3000, 4000, 5000, 10000 }, format_fade_ms), false, false, 0)
end

local function build_power(box)
  local raw = state.raw
  local display_card = card(box, "Display")
  display_card:pack_start(timeout_picker_row("Dim after", "dim_timeout",
    IDLE_TIMEOUT_CHOICES), false, false, 0)
  local level_options, level_seen = {}, {}
  for level = 10, 90, 10 do
    local value = tostring(level)
    level_seen[value] = true
    level_options[#level_options + 1] = {
      label = value .. "%",
      value = value,
      search = "brightness dim level " .. value .. "%",
    }
  end
  local current_level = tonumber(raw.dim_brightness) or 30
  current_level = math.max(1, math.min(100, math.floor(current_level)))
  if not level_seen[tostring(current_level)] then
    level_options[#level_options + 1] = {
      label = tostring(current_level) .. "%",
      value = tostring(current_level),
      search = "brightness dim level " .. tostring(current_level) .. "%",
    }
    table.sort(level_options, function(a, b)
      return tonumber(a.value) < tonumber(b.value)
    end)
  end
  display_card:pack_start(setting_row("Dim level", level_options,
    tostring(current_level) .. "%", function(value)
      if state.refreshing then return end
      local text = tostring(value)
      if tostring(T.load_raw().dim_brightness or "30") == text then return end
      change_setting("dim_brightness", { dim_brightness = text })
      -- screen.lua reads dim_brightness from theme.conf when dimming.
      set_status("Dim level: " .. text .. "%")
    end, { placeholder = "Search brightness levels…", height = 160 }),
    false, false, 0)
  display_card:pack_start(timeout_picker_row("Screen off after",
    "screen_off_timeout", IDLE_TIMEOUT_CHOICES), false, false, 0)

  local suspend_card = card(box, "Suspend")
  suspend_card:pack_start(timeout_picker_row("Delay", "suspend_timeout",
    { 0, 300, 600, 900, 1800, 2700, 3600, 7200, 10800, 14400 }), false, false, 0)
  suspend_card:pack_start(toggle_row("Lock before suspend",
    (raw.lock_before_suspend or "on") ~= "off", function(on)
      if state.refreshing then return end
      local value = on and "on" or "off"
      if tostring(T.load_raw().lock_before_suspend or "on") == value then return end
      change_setting("lock_before_suspend", { lock_before_suspend = value })
      set_status("Lock before suspend: " .. (on and "on" or "off"))
    end), false, false, 0)
end

local function notification_choices(current, choices, suffix)
  local out, seen = {}, {}
  local function add(value)
    value = math.max(1, math.min(100, math.floor((tonumber(value) or 0) + 0.5)))
    if not seen[value] then
      seen[value] = true
      out[#out + 1] = {
        label = tostring(value) .. suffix,
        value = tostring(value),
        search = tostring(value) .. suffix .. " notification threshold",
      }
    end
  end
  local cur = tonumber(current)
  if cur then add(cur) end
  for _, value in ipairs(choices or {}) do add(value) end
  table.sort(out, function(a, b) return tonumber(a.value) < tonumber(b.value) end)
  return out
end

local function format_notification_lead(minutes)
  minutes = tonumber(minutes) or 15
  if minutes >= 60 and minutes % 60 == 0 then
    local n = minutes / 60
    return tostring(n) .. " hour" .. (n == 1 and "" or "s")
  end
  return tostring(minutes) .. " minute" .. (minutes == 1 and "" or "s")
end

local function format_notification_timeout(ms)
  ms = tonumber(ms)
  if not ms or ms <= 0 then return "Never" end
  if ms >= 60000 and ms % 60000 == 0 then
    local n = ms / 60000
    return tostring(n) .. " minute" .. (n == 1 and "" or "s")
  end
  local n = ms / 1000
  return tostring(n) .. " second" .. (n == 1 and "" or "s")
end

local function build_notifications(box)
  local raw = state.raw
  local function add_toggle(target, label_text, key, default, status_prefix)
    local current = raw[key] ~= nil and raw[key] or default
    target:pack_start(toggle_row(label_text, current ~= "off", function(active)
      if state.refreshing then return end
      change_setting(key, { [key] = active and "on" or "off" })
      set_status(status_prefix .. ": " .. (active and "on" or "off"))
    end), false, false, 0)
  end
  local function add_percent(target, label_text, key, default, choices,
                             placeholder, status_prefix)
    local current = tonumber(raw[key]) or default
    local options = notification_choices(current, choices, "%")
    target:pack_start(setting_row(label_text, options,
      tostring(math.floor(current + 0.5)) .. "%", function(value)
        if state.refreshing then return end
        local text = tostring(value)
        local stored = T.load_raw()[key]
        if tostring(stored or tostring(default)) == text then return end
        change_setting(key, { [key] = text })
        set_status(status_prefix .. " at " .. text .. "%")
      end, { placeholder = placeholder, height = 190 }), false, false, 0)
  end
  local timeout = tonumber(raw.notifications_timeout) or 0
  local timeout_options, seen_timeout = {}, {}
  for _, ms in ipairs({ 0, 3000, 5000, 8000, 10000, 15000, 30000 }) do
    seen_timeout[ms] = true
    local label = format_notification_timeout(ms)
    timeout_options[#timeout_options + 1] = {
      label = label, value = tostring(ms),
      search = label .. " automatic dismiss notification timeout",
    }
  end
  if not seen_timeout[timeout] then
    local label = format_notification_timeout(timeout)
    timeout_options[#timeout_options + 1] = {
      label = label, value = tostring(timeout),
      search = label .. " automatic dismiss notification timeout",
    }
    table.sort(timeout_options, function(a, b)
      return tonumber(a.value) < tonumber(b.value)
    end)
  end
  local timing_card = card(box, "Behavior")
  timing_card:pack_start(setting_row("Automatic dismiss", timeout_options,
    format_notification_timeout(timeout), function(value)
      if state.refreshing then return end
      local text = tostring(value)
      if tostring(T.load_raw().notifications_timeout or "0") == text then return end
      change_setting("notifications_timeout", { notifications_timeout = text })
      set_status("Automatic dismiss: " .. format_notification_timeout(tonumber(value)))
    end, { placeholder = "Search durations…", height = 190 }),
    false, false, 0)

  local cal_card = card(box, "Calendar")
  cal_card:pack_start(toggle_row("Event reminders",
    raw.notifications_calendar ~= "off", function(active)
      if state.refreshing then return end
      change_setting("notifications_calendar", {
        notifications_calendar = active and "on" or "off" })
      set_status("Calendar reminders: " .. (active and "on" or "off"))
    end), false, false, 0)
  local lead = tonumber(raw.notifications_calendar_lead) or 15
  local lead_options, seen_lead = {}, {}
  for _, minutes in ipairs({ 5, 15, 30, 60, 120, 1440 }) do
    seen_lead[minutes] = true
    local label = format_notification_lead(minutes)
    lead_options[#lead_options + 1] = {
      label = label,
      value = tostring(minutes),
      search = label .. " calendar event reminder lead",
    }
  end
  if not seen_lead[lead] then
    local label = format_notification_lead(lead)
    lead_options[#lead_options + 1] = {
      label = label, value = tostring(lead),
      search = label .. " calendar event reminder lead",
    }
    table.sort(lead_options, function(a, b)
      return tonumber(a.value) < tonumber(b.value)
    end)
  end
  cal_card:pack_start(setting_row("Remind before", lead_options,
    format_notification_lead(lead), function(value)
      if state.refreshing then return end
      local text = tostring(value)
      if tostring(T.load_raw().notifications_calendar_lead or "15") == text then return end
      change_setting("notifications_calendar_lead", { notifications_calendar_lead = text })
      set_status("Calendar reminder lead: " .. format_notification_lead(value))
    end, { placeholder = "Search reminder times…", height = 190 }),
    false, false, 0)

  local Battery = require("signal.battery")
  if Battery.available() then
    local batt_card = card(box, "Battery")
    batt_card:pack_start(toggle_row("Low battery",
      raw.notifications_battery ~= "off", function(active)
        if state.refreshing then return end
        change_setting("notifications_battery", {
          notifications_battery = active and "on" or "off" })
        set_status("Low battery alert: " .. (active and "on" or "off"))
      end), false, false, 0)
    local threshold = tonumber(raw.notifications_battery_threshold) or 20
    local options = notification_choices(threshold,
      { 5, 10, 15, 20, 25, 30, 40, 50 }, "%")
    batt_card:pack_start(setting_row("Notify at", options,
      tostring(math.floor(threshold + 0.5)) .. "%", function(value)
        if state.refreshing then return end
        local text = tostring(value)
        if tostring(T.load_raw().notifications_battery_threshold or "20") == text then return end
        change_setting("notifications_battery_threshold", {
          notifications_battery_threshold = text })
        set_status("Low battery alert at " .. text .. "%")
      end, { placeholder = "Search battery percentages…", height = 190 }),
      false, false, 0)
    add_toggle(batt_card, "Battery full", "notifications_battery_full", "on",
      "Full battery alert")
  end

  local fs_card = card(box, "Disk space")
  fs_card:pack_start(toggle_row("Low disk space",
    raw.notifications_filesystem ~= "off", function(active)
      if state.refreshing then return end
      change_setting("notifications_filesystem", {
        notifications_filesystem = active and "on" or "off" })
      set_status("Low disk space alert: " .. (active and "on" or "off"))
    end), false, false, 0)
  local fs_threshold = tonumber(raw.notifications_filesystem_threshold) or 90
  local fs_options = notification_choices(fs_threshold,
    { 70, 75, 80, 85, 90, 95 }, "%")
  fs_card:pack_start(setting_row("Notify at", fs_options,
    tostring(math.floor(fs_threshold + 0.5)) .. "%", function(value)
      if state.refreshing then return end
      local text = tostring(value)
      if tostring(T.load_raw().notifications_filesystem_threshold or "90") == text then return end
      change_setting("notifications_filesystem_threshold", {
        notifications_filesystem_threshold = text })
      set_status("Low disk space alert at " .. text .. "%")
    end, { placeholder = "Search disk percentages…", height = 190 }),
    false, false, 0)
  add_percent(fs_card, "Inodes at", "notifications_filesystem_inode_threshold",
    90, { 70, 75, 80, 85, 90, 95 }, "Search inode percentages…",
    "Low disk inode alert")

  local mem_card = card(box, "Memory")
  add_toggle(mem_card, "High memory", "notifications_memory", "on",
    "High memory alert")
  add_percent(mem_card, "Notify at", "notifications_memory_threshold", 90,
    { 75, 80, 85, 90, 95 }, "Search memory percentages…", "High memory alert")

  local NotificationCore = require("signal.notifications")
  if #NotificationCore.thermal_sensors() > 0 then
    local thermal_card = card(box, "Temperature")
    add_toggle(thermal_card, "CPU temperature", "notifications_thermal",
      "on", "CPU temperature alert")
    local current = tonumber(raw.notifications_thermal_threshold) or 90
    local degree_options, seen_degrees = {}, {}
    local function add_degree(value)
      value = math.max(30, math.min(120, math.floor(tonumber(value) or 90)))
      if seen_degrees[value] then return end
      seen_degrees[value] = true
      degree_options[#degree_options + 1] = {
        label = tostring(value) .. "°C",
        value = tostring(value),
        search = tostring(value) .. "°C temperature threshold",
      }
    end
    add_degree(current)
    for _, value in ipairs({ 75, 80, 85, 90, 95, 100 }) do add_degree(value) end
    table.sort(degree_options, function(a, b)
      return tonumber(a.value) < tonumber(b.value)
    end)
    thermal_card:pack_start(setting_row("Notify at", degree_options,
      tostring(math.floor(current + 0.5)) .. "°C", function(value)
        if state.refreshing then return end
        local text = tostring(value)
        if tostring(T.load_raw().notifications_thermal_threshold or "90") == text then return end
        change_setting("notifications_thermal_threshold", {
          notifications_thermal_threshold = text })
        set_status("CPU temperature alert at " .. text .. "°C")
      end, { placeholder = "Search temperatures…", height = 190 }),
      false, false, 0)
  end

  local updates_card = card(box, "Updates")
  add_toggle(updates_card, "Updates available", "notifications_updates",
    "on", "Signal update alert")
  add_toggle(updates_card, "Build out of date", "notifications_build", "on",
    "Build alert")
  add_toggle(updates_card, "Restart required", "notifications_reboot", "on",
    "Restart alert")
end

local function format_percent(scale)
  local pct = (tonumber(scale) or 1) * 100
  if math.abs(pct - math.floor(pct + 0.5)) < 1e-6 then
    return string.format("%d%%", math.floor(pct + 0.5))
  end
  local text = string.format("%.2f", pct):gsub("0+$", ""):gsub("%.$", "")
  return text .. "%"
end

local function format_mode_hz(rate)
  rate = tonumber(rate) or 0
  if rate % 1000 == 0 then
    return string.format("%d Hz", math.floor(rate / 1000))
  end
  local text = string.format("%.3f", rate / 1000):gsub("0+$", ""):gsub("%.$", "")
  return text .. " Hz"
end

local function display_mode_label(m)
  return string.format("%d × %d @ %s", m.width, m.height, format_mode_hz(m.refresh_rate))
end

local function display_mode_value(m)
  return string.format("%dx%d@%.3f", m.width, m.height, tonumber(m.refresh_rate) / 1000)
end

local function display_output_setting_row(out, field, label_text, options, opts)
  opts = opts or {}
  local current = Display.settings_for(out, state.raw)[field]
  local current_label = opts.current_label
    and opts.current_label(current, out)
    or option_label(options, current)
  return setting_row(label_text, options, current_label, function(val)
    if state.refreshing then return end
    local now = Display.settings_for(out, T.load_raw())[field]
    if tostring(now) == tostring(val) then return end
    Display.set(out, field, val)
    change_setting("display:" .. tostring(out.key or out.name or "output") .. ":" .. field,
      nil, { rebuild = true })
    set_status(label_text .. ": " .. option_label(options, val))
  end, {
    placeholder = opts.placeholder or "Search…",
    height = opts.height or 190,
  })
end

-- Drag-to-arrange monitor editor: draws each enabled output as a scaled
-- rectangle, lets the user drag bodies to set logical position (snapping to
-- neighbours and the origin), and click a corner dot to mark an output primary.
local function build_arrangement(box)
  local outputs = Display.enabled_outputs(state.raw)
  if #outputs < 2 then return end
  local t = state.theme
  local font = t.font or "Source Sans Pro"
  local fs = tonumber(t.font_size) or 12

  local items = {}
  for _, out in ipairs(outputs) do
    local lw, lh = Display.logical_size(out)
    if not lw then
      local pw, ph = Display.physical_size(out)
      local sc = (out.logical and tonumber(out.logical.scale)) or 1
      lw = pw and math.max(320, math.floor(pw / sc + 0.5)) or nil
      lh = ph and math.max(200, math.floor(ph / sc + 0.5)) or nil
    end
    lw, lh = lw or 960, lh or 540
    local x, y = Display.position_of(out, state.raw)
    if x == nil and out.logical then
      -- No saved position: mirror Niri's actual (auto) placement so the preview
      -- matches what the compositor is really doing.
      local lx = tonumber(out.logical.x)
      local ly = tonumber(out.logical.y)
      if lx then x, y = lx, ly or 0 end
    end
    items[#items + 1] = { out = out, name = out.name or out.key or "Output",
      lw = lw, lh = lh, x = x, y = y }
  end

  -- Auto-place any output that still has no position (stacking right).
  table.sort(items, function(a, b) return tostring(a.out.key) < tostring(b.out.key) end)
  local px = 0
  for _, it in ipairs(items) do
    if it.x == nil then it.x, it.y = px, 0 end
    px = math.max(px, it.x + it.lw)
  end

  -- The largest monitor is the anchor: the grid forms a 3x3 around it, with the
  -- surrounding cells sized to the largest other monitor so every monitor has a
  -- full position on any side. Smaller monitors may sit at negative positions
  -- above/left of the anchor.
  local function anchor_and_others()
    local anchor = items[1]
    for _, it in ipairs(items) do
      if it.lw * it.lh > anchor.lw * anchor.lh then anchor = it end
    end
    local ow, oh = 0, 0
    for _, it in ipairs(items) do
      if it ~= anchor then
        ow = math.max(ow, it.lw)
        oh = math.max(oh, it.lh)
      end
    end
    return anchor, ow, oh
  end

  -- Anchor the largest monitor at the origin so the grid stays aligned.
  local function normalize_to_largest()
    local anchor = anchor_and_others()
    local sx, sy = anchor.x, anchor.y
    for _, it in ipairs(items) do
      it.x = it.x - sx
      it.y = it.y - sy
    end
  end
  normalize_to_largest()

  -- The full 3x3 grid bounds (the anchor plus one surrounding cell per side).
  local function full_bounds()
    local anchor, ow, oh = anchor_and_others()
    return anchor.x - ow, anchor.y - oh,
      anchor.x + anchor.lw + ow, anchor.y + anchor.lh + oh
  end

  -- Effective primary (explicit flag, else the first enabled output), shown as
  -- the checked radio dot and used as the drag target for the primary marker.
  local primary_out = Display.primary_output(state.raw)
  local primary_key = primary_out and primary_out.key or nil

  local area = Gtk.DrawingArea()
  area:set_size_request(600, 360)
  area:set_hexpand(true)
  for _, mask in ipairs({ "BUTTON_PRESS_MASK", "BUTTON_RELEASE_MASK",
    "POINTER_MOTION_MASK", "LEAVE_NOTIFY_MASK" }) do
    pcall(function() area:add_events(Gdk.EventMask[mask]) end)
  end

  local drag = nil
  local scale, ox, oy

  -- Fit the whole 3x3 grid into the drawing area and center it, returning the
  -- target transform. Recomputed after each commit so the canvas resizes to the
  -- full set of available positions.
  local function relayout(aw, ah)
    local minx, miny, maxx, maxy = full_bounds()
    local pad = 24
    local w, h = math.max(1, maxx - minx), math.max(1, maxy - miny)
    local ns = math.max(0.02, math.min((aw - 2 * pad) / w, (ah - 2 * pad) / h))
    local nox = (aw - w * ns) / 2 - minx * ns
    local noy = (ah - h * ns) / 2 - miny * ns
    return ns, nox, noy
  end

  local function ensure_transform(aw, ah)
    if not scale then scale, ox, oy = relayout(aw, ah) end
  end

  -- Smoothly animate the monitors into their new positions and the transform to
  -- its new target after a commit.
  local function animate_commit(moves, t_ns, t_ox, t_oy)
    local f_s, f_ox, f_oy = scale, ox, oy
    local start = GLib.get_monotonic_time() / 1000000
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 16, function()
      local now = GLib.get_monotonic_time() / 1000000
      local p = math.max(0, math.min(1, (now - start) / 0.22))
      local e = p * p * (3 - 2 * p)
      for _, mv in ipairs(moves) do
        mv.it.x = mv.from_x + (mv.to_x - mv.from_x) * e
        mv.it.y = mv.from_y + (mv.to_y - mv.from_y) * e
      end
      scale = f_s + (t_ns - f_s) * e
      ox = f_ox + (t_ox - f_ox) * e
      oy = f_oy + (t_oy - f_oy) * e
      area:queue_draw()
      if p >= 1 then
        for _, mv in ipairs(moves) do
          mv.it.x, mv.it.y = mv.to_x, mv.to_y
        end
        scale, ox, oy = t_ns, t_ox, t_oy
        return false
      end
      return true
    end)
  end

  -- Snap a dragged monitor's free position to the grid cell it lands in; nil
  -- when the cell is diagonal-only (rejected drop).
  local function snap_item(it, fx, fy)
    local others = {}
    for _, o in ipairs(items) do
      if o ~= it then others[#others + 1] = o end
    end
    return Display.snap_grid(fx, fy, it.lw, it.lh, others)
  end

  local function badge_center(it, s, bx, by)
    local rx = bx + it.x * s
    local ry = by + it.y * s
    return rx + it.lw * s - 15, ry + 15
  end

  area.on_draw = function(_, cr)
    local aw = area:get_allocated_width()
    local ah = area:get_allocated_height()
    ensure_transform(aw, ah)

    -- Tick-tac-toe grid lines: only the internal divisions (the anchor's edges
    -- extended), not the outer perimeter.
    local anchor = anchor_and_others()
    local gminx, gminy, gmaxx, gmaxy = full_bounds()
    local gr, gg, gb = Auto.hex_to_rgb(t.border)
    cr:set_source_rgba(gr, gg, gb, 0.28)
    cr:set_line_width(1)
    local xs = { anchor.x, anchor.x + anchor.lw }
    for _, gx in ipairs(xs) do
      local px = ox + gx * scale
      cr:move_to(px, oy + gminy * scale)
      cr:line_to(px, oy + gmaxy * scale)
      cr:stroke()
    end
    local ys = { anchor.y, anchor.y + anchor.lh }
    for _, gy in ipairs(ys) do
      local py = oy + gy * scale
      cr:move_to(ox + gminx * scale, py)
      cr:line_to(ox + gmaxx * scale, py)
      cr:stroke()
    end

    local desc = UIKit.make_desc(font, fs, false)
    for _, it in ipairs(items) do
      local rx = ox + it.x * scale
      local ry = oy + it.y * scale
      local rw = it.lw * scale
      local rh = it.lh * scale
      local primary = (it.out.key == primary_key)
      local r, g, b = Auto.hex_to_rgb(t.surface_alt)
      cr:new_path()
      rounded_rect(cr, rx, ry, rw, rh, 8)
      cr:set_source_rgb(r, g, b)
      cr:fill_preserve()
      local br, bg, bb = Auto.hex_to_rgb(t.border)
      cr:set_line_width(1)
      cr:set_source_rgb(br, bg, bb)
      cr:stroke()
      local lay, tw, th = UIKit.layout_text(cr, it.name, desc, math.max(0, rw - 12))
      UIKit.draw_text(cr, lay, rx + (rw - tw) / 2, ry + (rh - th) / 2, t.fg, 0.9)
      -- Primary radio dot (top-right): accent-filled with a checkmark when
      -- primary, outlined otherwise; clicking toggles which output is primary.
      local bx, by = badge_center(it, scale, ox, oy)
      if primary then
        local ar, ag, ab = Auto.hex_to_rgb(t.accent)
        cr:new_path()
        cr:arc(bx, by, 7, 0, 2 * math.pi)
        cr:set_source_rgb(ar, ag, ab)
        cr:fill()
        local cr2, cg2, cb2 = Auto.hex_to_rgb(t.accent_fg or "#ffffff")
        cr:set_line_width(2)
        cr:set_source_rgb(cr2, cg2, cb2)
        cr:move_to(bx - 3, by + 0.5)
        cr:line_to(bx - 0.5, by + 3)
        cr:line_to(bx + 3.5, by - 2.5)
        cr:stroke()
      else
        cr:new_path()
        cr:arc(bx, by, 7, 0, 2 * math.pi)
        cr:set_source_rgb(br, bg, bb)
        cr:set_line_width(1)
        cr:stroke()
      end
    end

    -- Ghost preview while dragging: translucent and tinted red when the cell is
    -- a rejected diagonal.
    if drag and drag.ghost then
      local g = drag.ghost
      local rx = ox + g.x * scale
      local ry = oy + g.y * scale
      local rw = drag.item.lw * scale
      local rh = drag.item.lh * scale
      local r, g2, b2 = Auto.hex_to_rgb(g.valid and t.accent or "#d64545")
      cr:set_source_rgba(r, g2, b2, 0.35)
      cr:new_path()
      rounded_rect(cr, rx, ry, rw, rh, 8)
      cr:fill()
      cr:set_source_rgba(r, g2, b2, 0.85)
      cr:set_line_width(2)
      cr:stroke()
    end
    return true
  end

  local function hit(x, y)
    ensure_transform(area:get_allocated_width(), area:get_allocated_height())
    for _, it in ipairs(items) do
      local bx, by = badge_center(it, scale, ox, oy)
      if (x - bx) ^ 2 + (y - by) ^ 2 <= 12 ^ 2 then return it, "badge" end
    end
    for _, it in ipairs(items) do
      local rx = ox + it.x * scale
      local ry = oy + it.y * scale
      if x >= rx and x <= rx + it.lw * scale and y >= ry and y <= ry + it.lh * scale then
        return it, "body"
      end
    end
    return nil, nil
  end

  area.on_button_press_event = function(_, event)
    local it, zone = hit(event.x, event.y)
    if not it then return false end
    if zone == "badge" then
      Display.set_primary(it.out)
      primary_key = it.out.key
      change_setting("display:" .. it.out.key .. ":primary", nil, { rebuild = true })
      set_status("Primary: " .. it.name)
      area:queue_draw()
      return true
    end
    ensure_transform(area:get_allocated_width(), area:get_allocated_height())
    drag = { item = it, start_x = it.x, start_y = it.y,
      mouse_x = event.x, mouse_y = event.y }
    return true
  end

  area.on_motion_notify_event = function(_, event)
    if not drag then return false end
    local fx = drag.start_x + (event.x - drag.mouse_x) / scale
    local fy = drag.start_y + (event.y - drag.mouse_y) / scale
    local gx, gy = snap_item(drag.item, fx, fy)
    if gx then drag.ghost = { x = gx, y = gy, valid = true }
    else drag.ghost = { x = fx, y = fy, valid = false } end
    area:queue_draw()
    return true
  end

  area.on_button_release_event = function(_, event)
    if not drag then return false end
    local it = drag.item
    local ghost = drag.ghost
    drag = nil
    if ghost and ghost.valid then
      -- Snapshot the pre-commit layout so the commit can animate into place.
      local old = {}
      for _, m in ipairs(items) do old[m] = { x = m.x, y = m.y } end
      local old_s, old_ox, old_oy = scale, ox, oy

      -- Commit the new arrangement and persist it.
      it.x, it.y = ghost.x, ghost.y
      normalize_to_largest()
      local new = {}
      for _, m in ipairs(items) do
        m.x = math.floor(m.x + 0.5)
        m.y = math.floor(m.y + 0.5)
        new[m] = { x = m.x, y = m.y }
        Display.set(m.out, "position", m.x .. "," .. m.y)
      end
      change_setting("display:arrangement", nil)
      set_status("Arranged " .. it.name)

      -- Reset to the old layout, then animate the monitors and transform into
      -- the committed arrangement.
      for _, m in ipairs(items) do
        local o = old[m]
        if o then m.x, m.y = o.x, o.y end
      end
      scale, ox, oy = old_s, old_ox, old_oy
      local t_ns, t_ox, t_oy =
        relayout(area:get_allocated_width(), area:get_allocated_height())
      local moves = {}
      for _, m in ipairs(items) do
        local o, n = old[m], new[m]
        if o and n then
          moves[#moves + 1] =
            { it = m, from_x = o.x, from_y = o.y, to_x = n.x, to_y = n.y }
        end
      end
      animate_commit(moves, t_ns, t_ox, t_oy)
    end
    area:queue_draw()
    return true
  end

  -- Keep the drag alive when the pointer briefly leaves the canvas (an implicit
  -- pointer grab still delivers the release), so a monitor can be dragged to
  -- any visible cell without the drag being cancelled at the edge.
  area.on_leave_notify_event = function()
    return false
  end

  box:pack_start(area, false, false, 0)
end

local function build_display(box)
  local outputs = Display.outputs()

  if #Display.enabled_outputs(state.raw) >= 2 then
    local arr = card(box, "Arrangement")
    build_arrangement(arr)
    local hint = label("Drag a display to move it · click its dot to set primary", "sig-help")
    hint:set_xalign(0.5)
    hint:set_margin_top(2)
    arr:pack_start(hint, false, false, 0)
    local reset = styled_button("Reset Arrangement", nil, function()
      Display.reset_positions()
      change_setting("display:reset-arrangement", nil, { rebuild = true })
      set_status("Arrangement reset")
    end, { valign = Gtk.Align.CENTER, halign = Gtk.Align.CENTER })
    reset:set_margin_top(6)
    arr:pack_start(reset, false, false, 0)
  end

  for _, out in ipairs(outputs) do
    local title = (#outputs == 1) and "Output" or (out.name or "Output")
    local c = card(box, title)

    if #outputs > 1 then
      c:pack_start(toggle_row("Enabled", Display.enabled(out, state.raw), function(on)
        if state.refreshing then return end
        Display.set(out, "enabled", on and "on" or "off")
        change_setting("display:" .. tostring(out.key or out.name or "output") .. ":enabled",
          nil, { rebuild = true })
        set_status("Display " .. (out.name or "") .. ": " .. (on and "On" or "Off"))
      end), false, false, 0)
    end

    local scale_options = {
      { label = "Auto", value = "auto", search = "auto default dpi" },
      { label = "100%", value = "1", search = "100% scale 1" },
      { label = "125%", value = "1.25", search = "125% scale fractional" },
      { label = "150%", value = "1.5", search = "150% scale fractional" },
      { label = "175%", value = "1.75", search = "175% scale fractional" },
      { label = "200%", value = "2", search = "200% scale 2" },
      { label = "225%", value = "2.25", search = "225% scale fractional" },
      { label = "250%", value = "2.5", search = "250% scale fractional" },
      { label = "300%", value = "3", search = "300% scale 3" },
    }
    c:pack_start(display_output_setting_row(out, "scale", "Scale", scale_options, {
      placeholder = "Search scale factors…",
      height = 160,
      current_label = function(val, o)
        if val == "auto" then
          local actual = o.logical and tonumber(o.logical.scale)
          if actual then return "Auto (" .. format_percent(actual) .. ")" end
          return "Auto"
        end
        return format_percent(val)
      end,
    }), false, false, 0)

    local mode_options = { { label = "Auto", value = "auto", search = "auto preferred mode" } }
    local seen_modes = {}
    local current_idx = tonumber(out.current_mode)
    for i, m in ipairs(out.modes or {}) do
      if m.width and m.height and m.refresh_rate then
        local value = display_mode_value(m)
        if not seen_modes[value] then
          seen_modes[value] = true
          local label = display_mode_label(m)
          local detail = nil
          if current_idx and (i - 1) == current_idx then detail = "Current"
          elseif m.is_preferred then detail = "Preferred" end
          mode_options[#mode_options + 1] = {
            label = label,
            value = value,
            detail = detail,
            search = label .. " " .. (detail or "") .. " resolution refresh",
          }
        end
      end
    end
    local cur_mode = Display.settings_for(out, state.raw).mode
    if cur_mode ~= "auto" and not seen_modes[cur_mode] then
      mode_options[#mode_options + 1] = {
        label = cur_mode, value = cur_mode, search = cur_mode .. " custom mode",
      }
    end
    c:pack_start(display_output_setting_row(out, "mode", "Resolution", mode_options, {
      placeholder = "Search resolutions and refresh rates…",
      height = 220,
      current_label = function(val)
        if val == "auto" then
          if current_idx then
            local m = (out.modes or {})[current_idx + 1]
            if m then return "Auto (" .. display_mode_label(m) .. ")" end
          end
          return "Auto"
        end
        return option_label(mode_options, val)
      end,
    }), false, false, 0)

    local orientation_options = {
      { label = "Normal", value = "normal", search = "normal landscape" },
      { label = "90°", value = "90", search = "90 rotate portrait" },
      { label = "180°", value = "180", search = "180 rotate inverted" },
      { label = "270°", value = "270", search = "270 rotate portrait" },
    }
    c:pack_start(display_output_setting_row(out, "transform", "Orientation",
      orientation_options, {
        placeholder = "Search orientations…",
        height = 160,
      }), false, false, 0)

    if out.vrr_supported then
      local vrr_options = {
        { label = "Off", value = "off", search = "off disabled" },
        { label = "On", value = "on", search = "on always adaptive sync freesync" },
        { label = "On demand", value = "on-demand", search = "on demand adaptive sync" },
      }
      c:pack_start(display_output_setting_row(out, "vrr", "Variable refresh",
        vrr_options, {
          placeholder = "Search variable refresh modes…",
          height = 160,
        }), false, false, 0)
    end
  end

  local compat = card(box, "Compatibility")
  compat:pack_start(toggle_row("Modeset on resume",
    (state.raw.display_reset_on_resume or "off") ~= "off", function(on)
      if state.refreshing then return end
      local value = on and "on" or "off"
      if (T.load_raw().display_reset_on_resume or "off") == value then return end
      change_setting("display_reset_on_resume", { display_reset_on_resume = value })
      set_status("Modeset on resume: " .. (on and "On" or "Off"))
    end), false, false, 0)
end

local function build_windows(box)
  local raw = state.raw
  local OPACITY_DEFAULTS = { win_opacity = 0.90, win_inactive_opacity = 0.65 }
  local function make_scale(key, title, opts)
    opts = opts or {}
    local m = metrics()
    local default_value = opts.default or OPACITY_DEFAULTS[key] or 0.90
    local lower = opts.lower or 0.10
    local upper = opts.upper or 1.00
    local status_suffix = opts.status_suffix or " opacity"
    local adj = Gtk.Adjustment({
      lower = lower, upper = upper, step_increment = 0.01, page_increment = 0.05,
      value = tonumber(raw[key]) or default_value,
    })
    local box_row = Gtk.Box({
      orientation = Gtk.Orientation.HORIZONTAL,
      spacing = m.spacing,
    })
    box_row:set_hexpand(true)
    local scale = Gtk.Scale({
      orientation = Gtk.Orientation.HORIZONTAL, adjustment = adj, digits = 2,
      draw_value = false, hexpand = true,
    })
    scale:set_value(tonumber(raw[key]) or default_value)
    local function format_scale(v)
      -- Fixed two-decimal precision for opacity/shadow scales (0.90, 0.65).
      return string.format("%.2f", tonumber(v) or 0)
    end
    local value = Gtk.Label({ label = format_scale(scale:get_value()) })
    value:get_style_context():add_class("sig-scale-value")
    value:set_size_request(52, -1)
    value:set_xalign(1.0)
    box_row:pack_start(scale, true, true, 0)
    box_row:pack_start(value, false, false, 0)
    scale:set_can_focus(true)
    state.scroll_focus_widgets = state.scroll_focus_widgets or {}
    state.scroll_focus_widgets[scale] = true
    pcall(function() scale:add_events(Gdk.EventMask.ENTER_NOTIFY_MASK) end)
    pcall(function() scale:add_events(Gdk.EventMask.LEAVE_NOTIFY_MASK) end)
    scale.on_enter_notify_event = function(s)
      state.hover_scroll_widget = s
      return false
    end
    scale.on_leave_notify_event = function(s)
      if state.hover_scroll_widget == s then state.hover_scroll_widget = nil end
      return false
    end
    scale.on_button_press_event = function(s)
      s:grab_focus()
      return false
    end
    scale.on_value_changed = function(s)
      local v = format_scale(s:get_value())
      value:set_text(v)
      if state.refreshing then return end
      state.scale_seq = state.scale_seq + 1
      local my = state.scale_seq
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 220, function()
        if not state.window or my ~= state.scale_seq then return false end
        change_setting(key, { [key] = v })
        set_status(title .. status_suffix .. ": " .. v)
        return false
      end)
    end
    return box_row
  end
  local focus_card = card(box, "Focus")
  focus_card:pack_start(row("Mode", pill_group({
    { label = "Click", value = "click" },
    { label = "Follow", value = "follow" },
  }, raw.focus_model or "follow", function(value)
    change_setting("focus_model", { focus_model = value })
    set_status("Focus model: " .. (value == "follow" and "focus follows mouse" or "click to focus"))
  end)), false, false, 0)
  focus_card:pack_start(toggle_row("Focus opened links",
    (raw.focus_browser_on_open or "on") ~= "off", function(on)
      local value = on and "on" or "off"
      change_setting("focus_browser_on_open", { focus_browser_on_open = value })
      set_status("Focus browser on opened links: " .. value)
    end), false, false, 0)

  local shadow_card = card(box, "Shadows")
  shadow_card:pack_start(toggle_row("Enabled", (raw.niri_shadow or "on") ~= "off",
    function(on)
      local value = on and "on" or "off"
      change_setting("niri_shadow", { niri_shadow = value })
      set_status("Window drop shadow: " .. value)
    end), false, false, 0)
  if raw.niri_shadow ~= "off" then
    shadow_card:pack_start(stepper_row("Softness", "niri_shadow_softness", 0, 128, 1, { unit = " px" }), false, false, 0)
    shadow_card:pack_start(stepper_row("Spread", "niri_shadow_spread", -32, 64, 1, { unit = " px" }), false, false, 0)
    shadow_card:pack_start(stepper_row("Offset X", "niri_shadow_offset_x", -64, 64, 1, { unit = " px" }), false, false, 0)
    shadow_card:pack_start(stepper_row("Offset Y", "niri_shadow_offset_y", -64, 64, 1, { unit = " px" }), false, false, 0)
    shadow_card:pack_start(row("Opacity", make_scale("niri_shadow_opacity", "Shadow", {
      lower = 0, upper = 1, default = 0.40, status_suffix = " shadow opacity",
    })), false, false, 0)
  end

  local opacity_card = card(box, "Opacity")
  opacity_card:pack_start(row("Active", make_scale("win_opacity", "Active")), false, false, 0)
  opacity_card:pack_start(row("Inactive", make_scale("win_inactive_opacity", "Inactive")), false, false, 0)

  local function animation_picker(label_text, key, options)
    local cur = tostring(state.raw[key] or options[1].value)
    return setting_row(label_text, options, option_label(options, cur), function(val)
      if state.refreshing then return end
      if tostring(T.load_raw()[key]) == tostring(val) then return end
      change_setting(key, { [key] = tostring(val) })
      set_status(label_text .. ": " .. option_label(options, val))
    end, { placeholder = "Search…", height = 170 })
  end

  local anim_card = card(box, "Animations")
  local speed_options = {
    { label = "Off", value = "off", search = "off disabled none" },
    { label = "Fast (0.75×)", value = "0.75", search = "fast quick" },
    { label = "Normal (1×)", value = "1", search = "normal default" },
    { label = "Smooth (1.5×)", value = "1.5", search = "smooth default" },
    { label = "Slow (2×)", value = "2", search = "slow relaxed" },
  }
  anim_card:pack_start(animation_picker("Speed", "niri_animation_slowdown", speed_options), false, false, 0)
  if (raw.niri_animation_slowdown or "1.5") ~= "off" then
    local curve_options = {
      { label = "Ease out expo", value = "ease-out-expo", search = "expo snappy ease out" },
      { label = "Ease out cubic", value = "ease-out-cubic", search = "cubic ease out" },
      { label = "Ease out quad", value = "ease-out-quad", search = "quad ease out" },
      { label = "Linear", value = "linear", search = "linear constant" },
    }
    anim_card:pack_start(stepper_row("Open duration", "niri_window_open_ms", 0, 800, 25, { unit = " ms" }), false, false, 0)
    anim_card:pack_start(animation_picker("Open curve", "niri_window_open_curve", curve_options), false, false, 0)
    anim_card:pack_start(stepper_row("Close duration", "niri_window_close_ms", 0, 800, 25, { unit = " ms" }), false, false, 0)
    anim_card:pack_start(animation_picker("Close curve", "niri_window_close_curve", curve_options), false, false, 0)
    anim_card:pack_start(stepper_row("Movement stiffness", "niri_animation_stiffness", 100, 2400, 100, {}), false, false, 0)
    anim_card:pack_start(stepper_row("Workspace stiffness", "niri_workspace_stiffness", 100, 2400, 100, {}), false, false, 0)
  end

  -- Windows page card order: Focus, Shadows, Opacity, Animations.
  local order = { focus_card, shadow_card, opacity_card, anim_card }
  for idx, body in ipairs(order) do
    local widget = body and body:get_parent()
    if widget and widget:get_parent() == box then
      box:reorder_child(widget, idx - 1)
    end
  end
end

local function preview_row(label_text)
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  local l = label(label_text, "sig-label")
  l:set_size_request(156, -1)
  box:pack_start(l, false, false, 0)
  local v = label("", "sig-value")
  v:set_line_wrap(true)
  v:set_hexpand(true)
  box:pack_start(v, true, true, 0)
  return box, v
end

local function build_datetime(box)
  local raw = state.raw
  local preview_time, preview_date, preview_week
  local function update_preview()
    if not preview_time then return end
    local now = os.time()
    local r = state.raw
    preview_time:set_text(DT.format_time(r, now))
    preview_date:set_text(DT.format_date_long(r, now))
    preview_week:set_text(table.concat(DT.weekday_labels(r), " "))
  end
  local clock = card(box, "Format")
  clock:pack_start(row("Time", pill_group({
    { label = "12-hour (AM/PM)", value = "12h" },
    { label = "24-hour", value = "24h" },
  }, raw.time_format or "24h", function(value)
    change_setting("time_format", { time_format = value }, { after = update_preview })
    set_status("Time format: " ..
      (value == "12h" and "12-hour (AM/PM)" or "24-hour"))
  end)), false, false, 0)
  clock:pack_start(row("Date", pill_group({
    { label = "Month Day", value = "month_day" },
    { label = "Day Month", value = "day_month" },
  }, raw.date_format or "month_day", function(value)
    change_setting("date_format", { date_format = value }, { after = update_preview })
    set_status("Date format: " ..
      (value == "day_month" and "Day Month" or "Month Day"))
  end)), false, false, 0)
  clock:pack_start(row("Week start", pill_group({
    { label = "Monday", value = "monday" },
    { label = "Sunday", value = "sunday" },
  }, raw.week_start or "monday", function(value)
    change_setting("week_start", { week_start = value }, { after = update_preview })
    set_status("Calendar week starts on " ..
      (value == "sunday" and "Sunday" or "Monday"))
  end)), false, false, 0)

  local now = os.time()
  local preview = card(box, "Preview")
  local t_row
  t_row, preview_time = preview_row("Time")
  preview:pack_start(t_row, false, false, 0)
  local d_row
  d_row, preview_date = preview_row("Date")
  preview:pack_start(d_row, false, false, 0)
  local w_row
  w_row, preview_week = preview_row("Week")
  preview:pack_start(w_row, false, false, 0)
  update_preview()
end

local function build_applications(box)
  local card_body = card(box, "Preferred")

  for _, role in ipairs(Apps.roles()) do
    local installed = Apps.candidates(role.id)
    local current = Apps.get(role.id)
    local pref_id = Preferred.preferred_id(role.id)

    if #installed == 0 then
      card_body:pack_start(info_row(role.label, "No installed application", "sig-help"),
        false, false, 0)
    else
      local options = {}
      local current_label = current or ""
      local has_current = false
      for _, e in ipairs(installed) do
        options[#options + 1] = {
          label = e.name or e.id,
          detail = e.id == pref_id and "★" or nil,
          value = e.id,
          search = e.id .. " " .. (e.comment or ""),
        }
        if e.id == current then
          current_label = e.name or e.id
          has_current = true
        end
      end
      if current and not has_current then
        local e = Apps.find(current)
        if e then
          table.insert(options, 1, {
            label = e.name or current,
            detail = current == pref_id and "★" or nil,
            value = current,
            search = current,
          })
          current_label = e.name or current
        end
      end
      local picker = searchable_picker(current_label, options, function(id)
        if not state.window then return end
        local ok, err = Apps.set(role.id, id)
        if not ok then
          set_status("Could not set " .. role.label .. ": " .. tostring(err), true)
          return
        end
        if role.id == "terminal" then
          pcall(require("signal.theme").render)
        end
        local e = Apps.find(id)
        set_status(role.label .. ": " .. (e and e.name or id))
        schedule_rebuild()
      end, {
        placeholder = "Search applications…",
      })
      card_body:pack_start(row(role.label, picker), false, false, 0)
    end
  end

  -- Startup applications (XDG autostart). Toggling writes Hidden=true/removes
  -- it; changes apply when the user next logs in. User items come first, then
  -- system items, each under its own heading.
  local Autostart = require("signal.autostart")
  local startup_body = card(box, "Startup")
  local startup = Autostart.list()
  if #startup == 0 then
    startup_body:pack_start(info_row("Startup applications", "None found", "sig-help"),
      false, false, 0)
  else
    local m = metrics()
    local function pack_entry(parent, entry)
      local block = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
      block:get_style_context():add_class("sig-startup")
      block:set_halign(Gtk.Align.FILL)
      local text = Gtk.Box({
        orientation = Gtk.Orientation.VERTICAL,
        spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
      })
      text:set_hexpand(true)
      local name = label(entry.name, "sig-startup-title")
      name:set_ellipsize(Pango.EllipsizeMode.END)
      text:pack_start(name, false, false, 0)
      if entry.comment and entry.comment ~= "" then
        local comment = label(entry.comment, "sig-startup-sub")
        comment:set_ellipsize(Pango.EllipsizeMode.END)
        text:pack_start(comment, false, false, 0)
      end
      block:pack_start(text, true, true, 0)
      block:pack_end(make_toggle_switch(entry.enabled, function(on)
        if state.refreshing then return end
        local ok, err = Autostart.set_enabled(entry.id, on)
        if not ok then
          set_status("Could not update startup app: " .. tostring(err), true)
          return
        end
        set_status(entry.name .. ": " .. (on and "starts at login" or "disabled at login"))
      end), false, false, 0)
      parent:pack_start(block, false, false, 0)
    end
    local user_entries, system_entries = {}, {}
    for _, entry in ipairs(startup) do
      if entry.user then user_entries[#user_entries + 1] = entry
      else system_entries[#system_entries + 1] = entry end
    end
    if #user_entries > 0 then
      local body = subsection(startup_body, "User")
      for _, entry in ipairs(user_entries) do pack_entry(body, entry) end
    end
    if #system_entries > 0 then
      local body = subsection(startup_body, "System")
      for _, entry in ipairs(system_entries) do pack_entry(body, entry) end
    end
    local note = label("Changes apply when you next log in", "sig-help")
    note:set_margin_top(metrics().spacing)
    startup_body:pack_start(note, false, false, 0)
  end

end

-- ---------------------------------------------------------------------------
-- Network / Bluetooth detail panes
-- ---------------------------------------------------------------------------

local NET_METHOD_LABELS = {
  auto = "Automatic (DHCP)",
  manual = "Manual",
  disabled = "Disabled",
  ["link-local"] = "Link-local",
  shared = "Shared",
}

local trimmed = U.trim

local function log_error_line(log_text, code, fallback)
  return U.log_error_line(log_text, code, fallback, { max_len = 80 })
end

local function add_feedback(parent, err, notice)
  if err and err ~= "" then
    local l = label(err, "sig-status sig-error")
    l:set_line_wrap(true)
    parent:pack_start(l, false, false, 0)
  elseif notice and notice ~= "" then
    local l = label(notice, "sig-status")
    l:set_line_wrap(true)
    parent:pack_start(l, false, false, 0)
  end
end

local function start_network_activate(conn)
  if not conn or state.network_job then return end
  U.mkdir(S.LOGS)
  local log = S.LOGS .. "/settings-network-activate.log"
  local status = S.LOGS .. "/settings-network-activate.status"
  os.remove(status)
  U.spawn(N.activate_command(conn), log, status)
  state.network_job = { status = status, log = log, conn = conn }
  state.network_error = ""
  state.network_notice = ""
  schedule_rebuild()
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 160, function()
    if not state.window then return false end
    local job = state.network_job
    if not job or not U.exists(job.status) then return job ~= nil end
    local code = tonumber((U.read(job.status) or "1"):match("%d+")) or 1
    local log_text = U.read(job.log) or ""
    os.remove(job.status)
    state.network_job = nil
    local lower = log_text:lower()
    local failed = code ~= 0 or lower:match("error:") ~= nil or lower:match("failed") ~= nil
    local name = job.conn.name ~= "" and job.conn.name or "connection"
    if failed then
      state.network_error = "Could not connect to " .. name .. ": " ..
        log_error_line(log_text, code, "Connection failed")
    else
      state.network_notice = "Connected to " .. name
    end
    if state.page == "network" then schedule_rebuild() end
    return false
  end)
end

local function start_bluetooth_job(device, kind)
  if not device or state.bluetooth_job then return end
  U.mkdir(S.LOGS)
  local log = S.LOGS .. "/settings-bluetooth-" .. kind .. ".log"
  local status = S.LOGS .. "/settings-bluetooth-" .. kind .. ".status"
  os.remove(status)
  local cmd = kind == "pair" and B.pair_command(device.address)
    or B.connect_command(device.address)
  U.spawn(cmd, log, status)
  state.bluetooth_job = {
    status = status, log = log, device = device, kind = kind,
    verb = kind == "pair" and "Pairing with " or "Connecting to ",
  }
  state.bluetooth_error = ""
  state.bluetooth_notice = ""
  schedule_rebuild()
  GLib.timeout_add(GLib.PRIORITY_DEFAULT, 160, function()
    if not state.window then return false end
    local job = state.bluetooth_job
    if not job or not U.exists(job.status) then return job ~= nil end
    local code = tonumber((U.read(job.status) or "1"):match("%d+")) or 1
    local log_text = U.read(job.log) or ""
    os.remove(job.status)
    state.bluetooth_job = nil
    local lower = log_text:lower()
    local failed = code ~= 0 or lower:match("failed") ~= nil or
      lower:match("not available") ~= nil
    if failed then
      state.bluetooth_error = "Could not " ..
        (job.kind == "pair" and "pair with " or "connect to ") ..
        job.device.name .. ": " .. log_error_line(log_text, code, "Bluetooth request failed")
    else
      state.bluetooth_notice = (job.kind == "pair" and "Paired with " or "Connected to ") ..
        job.device.name
    end
    if state.page == "bluetooth" then schedule_rebuild() end
    return false
  end)
end

local function build_network(box)
  local list, st = N.connections()
  if state.network_selected then
    local found = false
    for _, c in ipairs(list) do
      if c.uuid == state.network_selected then found = true; break end
    end
    if not found then
      state.network_selected = nil
      state.network_edit = nil
      state.network_form = nil
      state.network_confirm_delete = false
    end
  end

  local m = metrics()
  local net_card = card(box, "Connections")

  local active_count, primary = 0, nil
  for _, conn in ipairs(list) do
    if conn.active then
      active_count = active_count + 1
      if not primary then primary = conn end
    end
  end
  local status_text, status_class
  if not st.available then
    status_text = "NetworkManager (nmcli) is not available"
    status_class = "sig-help"
  elseif not primary then
    status_text = "No active connections"
    status_class = "sig-help"
  else
    local pname = primary.name ~= "" and primary.name or primary.type_label
    status_text = "Connected · " .. pname .. " (" .. primary.type_label .. ")"
    if active_count > 1 then
      status_text = status_text .. " +" .. tostring(active_count - 1)
    end
    status_class = "sig-conn-active"
  end
  net_card:pack_start(info_row("Status", status_text, status_class), false, false, 0)
  if state.network_job then
    local jname = state.network_job.conn.name ~= "" and state.network_job.conn.name
      or "connection"
    net_card:pack_start(info_row("Pending", "Connecting to " .. jname .. "…", "sig-help"),
      false, false, 0)
  end

  local wifi_st = N.status()
  local has_wifi = wifi_st.available and wifi_st.device ~= ""
  if has_wifi then
    local controls = button_row()
    local power_btn = styled_button(wifi_st.enabled and "Turn Off" or "Turn On",
      nil, function()
        defer(function()
          local want = not wifi_st.enabled
          require("signal.quick").clear_airplane()
          local ok, err = N.set_wifi(want)
          if not ok then
            state.network_error = "Could not " ..
              (want and "enable" or "disable") .. " Wi-Fi: " .. tostring(err)
          else
            state.network_error = ""
            state.network_notice = want and "Wi-Fi turned on" or "Wi-Fi turned off"
            if want then pcall(N.rescan_async) end
          end
          schedule_rebuild()
        end)
      end)
    power_btn:set_sensitive(wifi_st.available and state.network_job == nil)
    controls:pack_start(power_btn, false, false, 0)
    local scan_btn = styled_button("Scan", nil, function()
      defer(function()
        if not wifi_st.enabled then
          state.network_error = "Turn on Wi-Fi to scan"
          state.network_notice = ""
        elseif N.rescan_async() then
          state.network_error = ""
          state.network_notice = "Scanning for Wi-Fi networks…"
          GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1800, function()
            if state.window and state.page == "network" then schedule_rebuild() end
            return false
          end)
        else
          state.network_error = "Wi-Fi scan is not available"
          state.network_notice = ""
        end
        schedule_rebuild()
      end)
    end)
    scan_btn:set_sensitive(wifi_st.available and wifi_st.enabled and
      state.network_job == nil)
    controls:pack_start(scan_btn, false, false, 0)
    net_card:pack_start(row("Controls", controls), false, false, 0)
  else
    local refresh_btn = styled_button("Refresh", nil, function()
      state.network_error = ""
      state.network_notice = ""
      schedule_rebuild()
    end)
    refresh_btn:set_halign(Gtk.Align.START)
    net_card:pack_start(refresh_btn, false, false, 0)
  end

  if st.available and #list > 0 then
    for _, conn in ipairs(list) do
      local btn = Gtk.Button()
      btn:get_style_context():add_class("sig-conn")
      if state.network_selected == conn.uuid then
        btn:get_style_context():add_class("sig-selected")
      end
      btn:set_halign(Gtk.Align.FILL)
      forward_scroll(btn)
      local content = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
      local text_box = Gtk.Box({
        orientation = Gtk.Orientation.VERTICAL,
        spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
      })
      text_box:pack_start(label(conn.name, "sig-conn-title"), false, false, 0)
      local sub_parts = {}
      if conn.active then sub_parts[#sub_parts + 1] = "Active" end
      sub_parts[#sub_parts + 1] = conn.type_label
      if conn.device and conn.device ~= "" then sub_parts[#sub_parts + 1] = conn.device end
      if not conn.active and not conn.autoconnect then
        sub_parts[#sub_parts + 1] = "Autoconnect off"
      end
      text_box:pack_start(label(table.concat(sub_parts, " · "),
        conn.active and "sig-conn-active" or "sig-conn-sub"), false, false, 0)
      content:pack_start(text_box, true, true, 0)
      if conn.active then
        content:pack_end(label("Connected", "sig-conn-active"), false, false, 0)
      end
      btn:add(content)
      btn.on_clicked = function()
        if state.refreshing then return end
        defer(function()
          state.network_selected = conn.uuid
          state.network_edit = nil
          state.network_form = nil
          state.network_confirm_delete = false
          state.network_error = ""
          state.network_notice = ""
          schedule_rebuild()
        end)
      end
      net_card:pack_start(btn, false, false, 0)
    end
  end
  local selected_conn = nil
  for _, c in ipairs(list) do
    if c.uuid == state.network_selected then selected_conn = c; break end
  end
  if not selected_conn then
    add_feedback(net_card, state.network_error, state.network_notice)
    return
  end

  if state.network_edit == selected_conn.uuid and state.network_form then
    local form = state.network_form
    local edit_card = card(box, "Edit")
    add_feedback(edit_card, state.network_error, state.network_notice)
    local name_entry = Gtk.Entry()
    name_entry:set_text(form.name or "")
    name_entry:set_placeholder_text("Connection name")
    forward_scroll(name_entry)
    name_entry.on_changed = function(w)
      if state.refreshing then return end
      state.network_form.name = w:get_text()
    end
    edit_card:pack_start(row("Name", name_entry), false, false, 0)
    edit_card:pack_start(row("IPv4", pill_group({
      { label = "Automatic", value = "auto" },
      { label = "Manual", value = "manual" },
    }, form.method, function(value)
      if state.refreshing then return end
      state.network_form.method = value
      schedule_rebuild()
    end)), false, false, 0)
    if form.method == "manual" then
      local function entry_row(label_text, key, placeholder)
        local e = Gtk.Entry()
        e:set_text(form[key] or "")
        e:set_placeholder_text(placeholder)
        forward_scroll(e)
        e.on_changed = function(w)
          if state.refreshing then return end
          state.network_form[key] = w:get_text()
        end
        edit_card:pack_start(row(label_text, e), false, false, 0)
      end
      entry_row("Address", "address", "192.168.1.50/24")
      entry_row("Gateway", "gateway", "192.168.1.1")
      entry_row("DNS", "dns", "1.1.1.1, 8.8.8.8")
    end
    edit_card:pack_start(toggle_row("Autoconnect", form.autoconnect == true,
      function(value)
        if state.refreshing then return end
        state.network_form.autoconnect = value
        schedule_rebuild()
      end), false, false, 0)

    local btns = button_row({ own_line = true })
    btns:pack_start(styled_button("Cancel", nil, function()
      defer(function()
        state.network_edit = nil
        state.network_form = nil
        state.network_error = ""
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Save", { "sig-action", "sig-primary" }, function()
      defer(function()
        local f = state.network_form
        if not f then return end
        local name = trimmed(f.name)
        if name == "" then
          state.network_error = "Enter a connection name"
          schedule_rebuild()
          return
        end
        local address = trimmed(f.address)
        local gateway = trimmed(f.gateway)
        local dns = trimmed(f.dns)
        if f.method == "manual" then
          if address == "" then
            state.network_error = "Enter an IPv4 address (CIDR, e.g. 192.168.1.50/24)"
            schedule_rebuild()
            return
          end
          if not address:match("/") then address = address .. "/24" end
        else
          address, gateway, dns = "", "", ""
        end
        local ok, err = N.modify_connection(f.uuid, {
          name = name,
          autoconnect = f.autoconnect,
          ipv4_method = f.method,
          ipv4_addresses = address,
          ipv4_gateway = gateway,
          ipv4_dns = dns,
        })
        if not ok then
          state.network_error = "Could not save connection: " .. tostring(err)
          schedule_rebuild()
          return
        end
        state.network_edit = nil
        state.network_form = nil
        state.network_error = ""
        state.network_notice = "Saved changes to " .. name
        schedule_rebuild()
      end)
    end), false, false, 0)
    edit_card:pack_start(btns, false, false, 0)
    return
  end

  local d = N.connection_details(selected_conn.uuid)
  local details_card = card(box, "Details")
  add_feedback(details_card, state.network_error, state.network_notice)
  if state.network_job then
    local jname = state.network_job.conn.name ~= "" and state.network_job.conn.name
      or "connection"
    details_card:pack_start(info_row("Pending", "Connecting to " .. jname .. "…", "sig-help"),
      false, false, 0)
  end
  details_card:pack_start(info_row("Name", selected_conn.name), false, false, 0)
  local type_label = (d.type_label and d.type_label ~= "" and d.type_label)
    or selected_conn.type_label
  local device = (d.device and d.device ~= "" and d.device)
    or (d.interface_name and d.interface_name ~= "" and d.interface_name)
    or selected_conn.device or ""
  details_card:pack_start(info_row("Type", type_label ..
    (device ~= "" and (" · Device: " .. device) or "")), false, false, 0)
  details_card:pack_start(info_row("UUID", (d.uuid and d.uuid ~= "" and d.uuid)
    or selected_conn.uuid), false, false, 0)
  details_card:pack_start(info_row("State", selected_conn.active and "Active" or "Inactive",
    selected_conn.active and "sig-conn-active" or "sig-value"), false, false, 0)
  local autoconnect = selected_conn.autoconnect
  if d.autoconnect ~= nil then autoconnect = d.autoconnect end
  details_card:pack_start(info_row("Autoconnect", autoconnect and "On" or "Off"),
    false, false, 0)
  details_card:pack_start(info_row("IPv4",
    NET_METHOD_LABELS[d.ipv4_method] or d.ipv4_method or "—"), false, false, 0)
  if d.ipv4_addresses and d.ipv4_addresses ~= "" then
    details_card:pack_start(info_row("Address", d.ipv4_addresses), false, false, 0)
  end
  if d.ipv4_gateway and d.ipv4_gateway ~= "" then
    details_card:pack_start(info_row("Gateway", d.ipv4_gateway), false, false, 0)
  end
  if d.ipv4_dns and d.ipv4_dns ~= "" then
    details_card:pack_start(info_row("DNS", d.ipv4_dns), false, false, 0)
  end

  if state.network_confirm_delete then
    local warn = label("Remove this saved connection from NetworkManager?",
      "sig-status sig-error")
    warn:set_line_wrap(true)
    details_card:pack_start(warn, false, false, 0)
    local btns = button_row({ own_line = true })
    btns:pack_start(styled_button("Cancel", nil, function()
      defer(function()
        state.network_confirm_delete = false
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Delete", { "sig-action", "sig-danger" },
      function()
        defer(function()
          local ok, err = N.delete_connection(selected_conn)
          state.network_confirm_delete = false
          if not ok then
            state.network_error = "Could not delete connection: " .. tostring(err)
          else
            state.network_selected = nil
            state.network_edit = nil
            state.network_form = nil
            state.network_error = ""
            state.network_notice = "Deleted " .. selected_conn.name
          end
          schedule_rebuild()
        end)
      end), false, false, 0)
    details_card:pack_start(btns, false, false, 0)
  else
    local busy = state.network_job ~= nil
    local btns = button_row()
    local function add_action(text, classes, cb)
      local b = styled_button(text, classes, cb)
      b:set_sensitive(not busy)
      b:set_opacity(busy and 0.45 or 1)
      btns:pack_start(b, false, false, 0)
    end
    add_action(selected_conn.active and "Disconnect" or "Connect",
      selected_conn.active and nil or { "sig-action", "sig-primary" }, function()
      defer(function()
        if selected_conn.active then
          local ok, err = N.deactivate(selected_conn)
          if not ok then
            state.network_error = "Could not disconnect: " .. tostring(err)
          else
            state.network_error = ""
            state.network_notice = "Disconnected from " .. selected_conn.name
          end
          schedule_rebuild()
        else
          start_network_activate(selected_conn)
        end
      end)
    end)
    add_action(autoconnect and "Disable autoconnect" or "Enable autoconnect", nil, function()
      defer(function()
        local ok, err = N.set_autoconnect(selected_conn, not autoconnect)
        if not ok then
          state.network_error = "Could not update autoconnect: " .. tostring(err)
        else
          state.network_error = ""
          state.network_notice = "Autoconnect " .. (autoconnect and "disabled" or "enabled") ..
            " for " .. selected_conn.name
        end
        schedule_rebuild()
      end)
    end)
    add_action("Edit…", nil, function()
      defer(function()
        state.network_edit = selected_conn.uuid
        state.network_form = {
          uuid = selected_conn.uuid,
          name = (d.id and d.id ~= "" and d.id) or selected_conn.name or "",
          method = (d.ipv4_method == "manual") and "manual" or "auto",
          address = d.configured_addresses or "",
          gateway = d.configured_gateway or "",
          dns = d.configured_dns or "",
          autoconnect = autoconnect,
        }
        state.network_confirm_delete = false
        state.network_error = ""
        state.network_notice = ""
        schedule_rebuild()
      end)
    end)
    add_action("Delete", { "sig-action", "sig-danger" }, function()
      defer(function()
        state.network_confirm_delete = true
        schedule_rebuild()
      end)
    end)
    details_card:pack_start(row("Actions", btns), false, false, 0)
  end
end

local function build_bluetooth(box)
  if state.bluetooth_poll_id then
    pcall(GLib.source_remove, state.bluetooth_poll_id)
    state.bluetooth_poll_id = nil
  end
  local list, st = B.devices()
  local function bt_sig(list2, st2)
    local parts = {}
    for _, d in ipairs(list2) do
      parts[#parts + 1] = table.concat({
        tostring(d.address), d.connected and "1" or "0",
        d.paired and "1" or "0", d.trusted and "1" or "0",
        d.blocked and "1" or "0", tostring(d.battery or ""),
        tostring(d.name or ""),
      }, ":")
    end
    return tostring(st2.powered) .. "|" .. tostring(st2.discovering) .. "|" ..
      tostring(st2.connected_count) .. "|" .. table.concat(parts, ";")
  end
  local initial_bt_sig = bt_sig(list, st)
  state.bluetooth_poll_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 1500, function()
    if not state.window or state.page ~= "bluetooth" then
      state.bluetooth_poll_id = nil
      return false
    end
    if state.bluetooth_job then return true end
    local list2, st2 = B.devices()
    if bt_sig(list2, st2) ~= initial_bt_sig then
      state.bluetooth_poll_id = nil
      schedule_rebuild()
      return false
    end
    return true
  end)
  if state.bluetooth_selected then
    local found = false
    for _, d in ipairs(list) do
      if d.address == state.bluetooth_selected then found = true; break end
    end
    if not found then
      state.bluetooth_selected = nil
      state.bluetooth_confirm_forget = false
    end
  end

  local m = metrics()
  local bt_card = card(box, "Devices")
  local status_text, status_class
  if not st.available then
    status_text = "BlueZ (bluetoothctl) is not available"
    status_class = "sig-help"
  elseif not st.controller then
    status_text = "No Bluetooth controller found"
    status_class = "sig-help"
  elseif not st.powered then
    status_text = "Bluetooth is off"
    status_class = "sig-help"
  elseif st.connected_count > 0 then
    if st.connected_count == 1 then
      status_text = "Connected to " ..
        (st.connected_name ~= "" and st.connected_name or "device")
    else
      status_text = tostring(st.connected_count) .. " devices connected"
    end
    status_class = "sig-conn-active"
  else
    status_text = st.alias ~= "" and ("On · " .. st.alias) or "Bluetooth is on"
    status_class = "sig-help"
  end
  bt_card:pack_start(info_row("Status", status_text, status_class), false, false, 0)
  if st.controller and st.address ~= "" then
    bt_card:pack_start(info_row("Adapter",
      (st.alias ~= "" and (st.alias .. " · ") or "") .. st.address), false, false, 0)
  end
  if state.bluetooth_job then
    local job = state.bluetooth_job
    bt_card:pack_start(info_row("Pending", job.verb .. job.device.name .. "…", "sig-help"),
      false, false, 0)
  end

  local controls = button_row()
  local power_btn = styled_button(st.powered and "Turn Off" or "Turn On", nil, function()
    defer(function()
      local want = not st.powered
      require("signal.quick").clear_airplane()
      local ok, err = B.set_power(want)
      if not ok then
        state.bluetooth_error = "Could not " .. (want and "enable" or "disable") ..
          " Bluetooth: " .. tostring(err)
      else
        state.bluetooth_error = ""
        state.bluetooth_notice = want and "Bluetooth turned on" or "Bluetooth turned off"
        if want then pcall(B.start_scan, 6) end
      end
      schedule_rebuild()
    end)
  end)
  power_btn:set_sensitive(st.available and st.controller and state.bluetooth_job == nil)
  controls:pack_start(power_btn, false, false, 0)
  local scan_btn = styled_button("Scan", nil, function()
    defer(function()
      if B.start_scan(6) then
        state.bluetooth_error = ""
        state.bluetooth_notice = "Scanning for nearby devices…"
      else
        state.bluetooth_error = "Bluetooth is not available"
      end
      schedule_rebuild()
    end)
  end)
  scan_btn:set_sensitive(st.available and st.controller and st.powered and
    state.bluetooth_job == nil)
  controls:pack_start(scan_btn, false, false, 0)
  bt_card:pack_start(row("Controls", controls), false, false, 0)

  if st.available and st.controller and st.powered and #list > 0 then
    for _, dev in ipairs(list) do
      local btn = Gtk.Button()
      btn:get_style_context():add_class("sig-conn")
      if state.bluetooth_selected == dev.address then
        btn:get_style_context():add_class("sig-selected")
      end
      btn:set_halign(Gtk.Align.FILL)
      forward_scroll(btn)
      local content = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
      local text_box = Gtk.Box({
        orientation = Gtk.Orientation.VERTICAL,
        spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
      })
      text_box:pack_start(label(dev.name, "sig-conn-title"), false, false, 0)
      local states = {}
      if dev.connected then states[#states + 1] = "Connected" end
      if dev.paired then states[#states + 1] = "Paired" end
      if dev.trusted then states[#states + 1] = "Trusted" end
      if dev.blocked then states[#states + 1] = "Blocked" end
      if #states == 0 then states[1] = "Available" end
      local sub = table.concat(states, " · ") .. " · " .. dev.address
      text_box:pack_start(label(sub,
        dev.connected and "sig-conn-active"
          or (dev.blocked and "sig-status sig-error" or "sig-conn-sub")), false, false, 0)
      content:pack_start(text_box, true, true, 0)
      if dev.connected then
        content:pack_end(label("Connected", "sig-conn-active"), false, false, 0)
      end
      btn:add(content)
      btn.on_clicked = function()
        if state.refreshing then return end
        defer(function()
          state.bluetooth_selected = dev.address
          state.bluetooth_confirm_forget = false
          state.bluetooth_error = ""
          state.bluetooth_notice = ""
          schedule_rebuild()
        end)
      end
      bt_card:pack_start(btn, false, false, 0)
    end
  end

  local selected_dev = nil
  for _, d in ipairs(list) do
    if d.address == state.bluetooth_selected then selected_dev = d; break end
  end
  if not selected_dev then
    add_feedback(bt_card, state.bluetooth_error, state.bluetooth_notice)
    return
  end

  local detail_card = card(box, "Details")
  add_feedback(detail_card, state.bluetooth_error, state.bluetooth_notice)
  if state.bluetooth_job then
    local job = state.bluetooth_job
    detail_card:pack_start(info_row("Pending", job.verb .. job.device.name .. "…", "sig-help"),
      false, false, 0)
  end
  detail_card:pack_start(info_row("Name", selected_dev.name), false, false, 0)
  detail_card:pack_start(info_row("Address", selected_dev.address), false, false, 0)
  local states = {}
  if selected_dev.connected then states[#states + 1] = "Connected" end
  if selected_dev.paired then states[#states + 1] = "Paired" end
  if selected_dev.trusted then states[#states + 1] = "Trusted" end
  if selected_dev.blocked then states[#states + 1] = "Blocked" end
  if #states == 0 then states[1] = "Available" end
  detail_card:pack_start(info_row("State", table.concat(states, " · "),
    selected_dev.connected and "sig-conn-active"
      or (selected_dev.blocked and "sig-status sig-error" or "sig-value")), false, false, 0)
  if selected_dev.battery and selected_dev.battery ~= "" then
    detail_card:pack_start(info_row("Battery", selected_dev.battery), false, false, 0)
  end
  if selected_dev.class and selected_dev.class ~= "" then
    detail_card:pack_start(info_row("Class", selected_dev.class), false, false, 0)
  end

  if state.bluetooth_confirm_forget then
    local warn = label("Forget this device? This removes it from BlueZ.", "sig-status sig-error")
    warn:set_line_wrap(true)
    detail_card:pack_start(warn, false, false, 0)
    local btns = button_row({ own_line = true })
    btns:pack_start(styled_button("Cancel", nil, function()
      defer(function()
        state.bluetooth_confirm_forget = false
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Forget", { "sig-action", "sig-danger" }, function()
      defer(function()
        local ok, err = B.remove(selected_dev.address)
        state.bluetooth_confirm_forget = false
        if not ok then
          state.bluetooth_error = "Could not forget device: " .. tostring(err)
        else
          state.bluetooth_selected = nil
          state.bluetooth_error = ""
          state.bluetooth_notice = "Forgot " .. selected_dev.name
        end
        schedule_rebuild()
      end)
    end), false, false, 0)
    detail_card:pack_start(btns, false, false, 0)
  else
    local busy = state.bluetooth_job ~= nil
    local btns = button_row()
    local function add_action(text, classes, cb)
      local b = styled_button(text, classes, cb)
      b:set_sensitive(not busy)
      b:set_opacity(busy and 0.45 or 1)
      btns:pack_start(b, false, false, 0)
    end
    local primary_label = selected_dev.connected and "Disconnect"
      or (selected_dev.paired and "Connect" or "Pair")
    local primary_classes = selected_dev.connected and nil or { "sig-action", "sig-primary" }
    add_action(primary_label, primary_classes, function()
      defer(function()
        if selected_dev.connected then
          local ok, err = B.disconnect(selected_dev.address)
          if not ok then
            state.bluetooth_error = "Could not disconnect: " .. tostring(err)
          else
            state.bluetooth_error = ""
            state.bluetooth_notice = "Disconnected from " .. selected_dev.name
          end
          schedule_rebuild()
        elseif selected_dev.paired then
          start_bluetooth_job(selected_dev, "connect")
        else
          start_bluetooth_job(selected_dev, "pair")
        end
      end)
    end)
    if selected_dev.paired then
      add_action(selected_dev.trusted and "Untrust" or "Trust", nil, function()
        defer(function()
          local ok, err
          if selected_dev.trusted then
            ok, err = B.untrust(selected_dev.address)
          else
            ok, err = B.trust(selected_dev.address)
          end
          if not ok then
            state.bluetooth_error = "Could not update trust: " .. tostring(err)
          else
            state.bluetooth_error = ""
            state.bluetooth_notice = (selected_dev.trusted and "Untrusted " or "Trusted ") ..
              selected_dev.name
          end
          schedule_rebuild()
        end)
      end)
    end
    add_action(selected_dev.blocked and "Unblock" or "Block", nil, function()
      defer(function()
        local ok, err
        if selected_dev.blocked then
          ok, err = B.unblock(selected_dev.address)
        else
          ok, err = B.block(selected_dev.address)
        end
        if not ok then
          state.bluetooth_error = "Could not update block: " .. tostring(err)
        else
          state.bluetooth_error = ""
          state.bluetooth_notice = (selected_dev.blocked and "Unblocked " or "Blocked ") ..
            selected_dev.name
        end
        schedule_rebuild()
      end)
    end)
    add_action("Forget", { "sig-action", "sig-danger" }, function()
      defer(function()
        state.bluetooth_confirm_forget = true
        schedule_rebuild()
      end)
    end)
    detail_card:pack_start(row("Actions", btns), false, false, 0)
  end
end

local function account_summary(acc)
  local parts = {}
  if acc.email ~= "" and acc.email ~= acc.name then parts[#parts + 1] = acc.email end
  if acc.calendar_url ~= "" then
    local kind = acc.calendar_type == "caldav" and "CalDAV"
      or (acc.calendar_type == "local" and "Local calendar" or "ICS feed")
    parts[#parts + 1] = kind
  end
  if acc.imap_host ~= "" then parts[#parts + 1] = "Mail · " .. acc.imap_host end
  return table.concat(parts, " · ")
end

local function build_accounts(box)
  local accounts = Cal.load_accounts()
  local m = metrics()
  local caps = OA.capabilities()
  local goa_accounts = {}
  if caps.goa then
    local ok_goa, list = pcall(OA.accounts)
    if ok_goa and type(list) == "table" then goa_accounts = list end
  end
  do
    local parts = {}
    for _, a in ipairs(goa_accounts) do
      parts[#parts + 1] = a.id .. ":" .. a.provider_type .. ":" ..
        tostring(a.calendar) .. ":" .. tostring(a.mail)
    end
    state.accounts_goa_sig = table.concat(parts, "|")
  end
  local raw, t = state.raw, state.theme
  -- Account avatar for the lock and login screens.
  local avatar_card = card(box, "Avatar")
  local avatar_preview_src = Avatar.preview_path(t)
  local avatar_pb = nil
  if avatar_preview_src then
    local okp, pb = pcall(GdkPixbuf.Pixbuf.new_from_file_at_scale,
      avatar_preview_src, 144, 144, true)
    if okp then avatar_pb = pb end
  end
  local avatar_area = Gtk.DrawingArea({ width_request = 72, height_request = 72 })
  avatar_area:set_halign(Gtk.Align.START)
  avatar_area.on_draw = function(_, cr)
    local th = state.theme or t
    local cx, cy, r = 36, 36, 34
    cr:save()
    cr:arc(cx, cy, r, 0, 2 * math.pi)
    cr:clip()
    local sr, sg, sb = Auto.hex_to_rgb(th.surface_alt or "#2a2521")
    cr:set_source_rgb(sr, sg, sb)
    cr:paint()
    if avatar_pb then
      local iw, ih = avatar_pb:get_width(), avatar_pb:get_height()
      local sc = math.min((2 * r) / iw, (2 * r) / ih)
      local dw, dh = iw * sc, ih * sc
      cr:translate(cx - dw / 2, cy - dh / 2)
      cr:scale(sc, sc)
      Gdk.cairo_set_source_pixbuf(cr, avatar_pb, 0, 0)
      cr:paint()
    else
      Icons.draw_centered(cr, "\u{e7fd}", cx, cy, Icons.desc(34),
        th.muted or "#a3a8ad", 0.85)
    end
    cr:restore()
    cr:arc(cx, cy, r, 0, 2 * math.pi)
    local br, bg, bb = Auto.hex_to_rgb(th.border or "#555555")
    cr:set_source_rgb(br, bg, bb)
    cr:set_line_width(1)
    cr:stroke()
    return true
  end
  local avatar_row = Gtk.Box({
    orientation = Gtk.Orientation.HORIZONTAL,
    spacing = metrics().spacing,
  })
  avatar_row:set_halign(Gtk.Align.START)
  avatar_row:pack_start(avatar_area, false, false, 0)
  local choose_avatar = styled_button("Choose Image…", nil, function()
    defer(function()
      if not state.window then return end
      local dlg = Gtk.FileChooserDialog({
        title = "Choose avatar",
        transient_for = state.window,
        action = Gtk.FileChooserAction.OPEN,
      })
      dlg:add_button("Cancel", Gtk.ResponseType.CANCEL)
      dlg:add_button("Choose", Gtk.ResponseType.ACCEPT)
      dlg:set_modal(true)
      local pics = S.HOME .. "/Pictures"
      if U.exists(pics) then dlg:set_current_folder(pics) end
      local filter = Gtk.FileFilter()
      filter:set_name("Images")
      filter:add_pixbuf_formats()
      dlg:add_filter(filter)
      dlg.on_response = function(d, response)
        local filename = nil
        if response == Gtk.ResponseType.ACCEPT then filename = d:get_filename() end
        d:destroy()
        if not filename then return end
        defer(function()
          if not state.window then return end
          if state.avatar_backup == nil then
            local face = S.HOME .. "/.face"
            if U.exists(face) then
              U.mkdir(S.CACHE)
              local dest = S.CACHE .. "/settings-avatar-backup-" ..
                tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999))
              local ok_cp = U.run("cp -f -- " .. U.shell_quote(face) .. " " ..
                U.shell_quote(dest), { log = "/dev/null" })
              state.avatar_backup = ok_cp and dest or false
            else
              state.avatar_backup = false
            end
          end
          local ok_face, err_face = Avatar.install(filename)
          if not ok_face then
            set_status(tostring(err_face), true)
            return
          end
          state.avatar_changed = true
          change_setting("avatar", nil, { rebuild = true })
          set_status("Avatar updated")
        end)
      end
      dlg:show_all()
    end)
  end, { valign = Gtk.Align.CENTER })
  avatar_row:pack_start(choose_avatar, false, false, 0)
  avatar_card:pack_start(row("Image", avatar_row), false, false, 0)


  local acct = UserAccount.info()
  local profile_card = card(box, "Profile")
  local function account_entry(label_text, value, placeholder)
    local e = Gtk.Entry()
    e:set_text(value or "")
    e:set_placeholder_text(placeholder or "")
    e:set_hexpand(true)
    forward_scroll(e)
    return row(label_text, e), e
  end
  local name_row, name_entry = account_entry("Full name", acct.real_name, "Display name")
  local email_row, email_entry = account_entry("Email", acct.email, "Optional")
  local loc_row, loc_entry = account_entry("Location", acct.location, "Optional")
  profile_card:pack_start(info_row("Username", acct.user), false, false, 0)
  profile_card:pack_start(name_row, false, false, 0)
  profile_card:pack_start(email_row, false, false, 0)
  profile_card:pack_start(loc_row, false, false, 0)
  profile_card:pack_start(info_row("Home", acct.home), false, false, 0)

  -- Profile fields save automatically: debounce while typing, and flush when
  -- the field loses focus, Enter is pressed, the page is rebuilt, or the
  -- window closes.
  local profile_draft = {
    name = acct.real_name or "",
    email = acct.email or "",
    location = acct.location or "",
  }
  local profile_saved = {
    name = U.trim(acct.real_name or ""),
    email = U.trim(acct.email or ""),
    location = U.trim(acct.location or ""),
  }
  local profile_dirty = false
  local profile_timer = nil

  local function commit_profile()
    local full = U.trim(profile_draft.name or "")
    local email = U.trim(profile_draft.email or "")
    local location = U.trim(profile_draft.location or "")
    if full == "" then
      set_status("Full name cannot be empty", true)
      return false
    end
    if full == profile_saved.name and email == profile_saved.email and
       location == profile_saved.location then
      profile_dirty = false
      return true
    end
    local ok, err = UserAccount.update({
      RealName = full, Email = email, Location = location,
    })
    if not ok then
      set_status("Profile update failed: " .. tostring(err), true)
      return false
    end
    profile_saved = { name = full, email = email, location = location }
    profile_dirty = false
    T.reset_identity_cache()
    if change_setting("profile", nil) then
      set_status("Profile updated")
      return true
    end
    set_status("Profile updated — theme refresh failed", true)
    return false
  end

  local function profile_changed()
    if state.refreshing then return end
    profile_draft.name = name_entry:get_text() or ""
    profile_draft.email = email_entry:get_text() or ""
    profile_draft.location = loc_entry:get_text() or ""
    profile_dirty = true
    if profile_timer then
      pcall(GLib.source_remove, profile_timer)
      profile_timer = nil
    end
    profile_timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 650, function()
      profile_timer = nil
      if state.window then commit_profile() end
      return false
    end)
  end

  local function flush_profile()
    if profile_timer then
      pcall(GLib.source_remove, profile_timer)
      profile_timer = nil
    end
    if profile_dirty then return commit_profile() end
    return true
  end

  for _, entry in ipairs({ name_entry, email_entry, loc_entry }) do
    entry.on_changed = profile_changed
    entry.on_activate = function()
      flush_profile()
      return true
    end
    entry.on_focus_out_event = function()
      flush_profile()
      return false
    end
  end
  state.profile_flush = flush_profile
  if os.getenv("SIGNAL_SETTINGS_SMOKE_PROFILE_UI") == "1" then
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 30, function()
      if not state.window then return false end
      name_entry:set_text("Signal Smoke")
      email_entry:set_text("smoke@example.com")
      loc_entry:set_text("Test Lab")
      return false
    end)
  end

  local goa_bin = OA.ui_binary()
  local connections_card = card(box, "Connections")

  if caps.goa then
    if #goa_accounts > 0 then
      for _, acc in ipairs(goa_accounts) do
        local btn = Gtk.Button()
        btn:get_style_context():add_class("sig-conn")
        btn:set_halign(Gtk.Align.FILL)
        forward_scroll(btn)
        local content = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
        local text_box = Gtk.Box({
          orientation = Gtk.Orientation.VERTICAL,
          spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
        })
        text_box:pack_start(label(acc.provider_name, "sig-conn-title"), false, false, 0)
        local sub = acc.presentation_identity ~= "" and acc.presentation_identity or acc.email
        if sub ~= "" and sub ~= acc.provider_name then
          text_box:pack_start(label(sub, "sig-conn-sub"), false, false, 0)
        end
        content:pack_start(text_box, true, true, 0)
        local badges = {}
        if acc.calendar then badges[#badges + 1] = "Calendar" end
        if acc.mail then badges[#badges + 1] = "Mail" end
        if #badges > 0 then
          content:pack_end(label(table.concat(badges, " · "), "sig-conn-active"), false, false, 0)
        end
        btn:add(content)
        btn.on_clicked = function()
          if state.refreshing then return end
          defer(function()
            if not goa_bin then
              state.accounts_error = "Install gnome-online-accounts-gtk to manage connections"
              schedule_rebuild()
              return
            end
            U.spawn_detached("env -u LD_PRELOAD " .. U.shell_quote(goa_bin))
          end)
        end
        connections_card:pack_start(btn, false, false, 0)
      end
    end
    local online_actions = button_row()
    if goa_bin then
      online_actions:pack_start(styled_button(
        #goa_accounts == 0 and "Add" or "Manage",
        { "sig-action", "sig-primary" }, function()
          defer(function()
            U.spawn_detached("env -u LD_PRELOAD " .. U.shell_quote(goa_bin))
          end)
        end), false, false, 0)
    end
    online_actions:pack_start(styled_button("Refresh", nil, function()
      defer(function()
        state.accounts_goa_sig = nil
        schedule_rebuild()
      end)
    end), false, false, 0)
    connections_card:pack_start(online_actions, false, false, 0)
  end

  local advanced = subsection(connections_card, "Advanced")
  if state.accounts_selected then
    local found = false
    for _, a in ipairs(accounts) do
      if a.id == state.accounts_selected then found = true; break end
    end
    if not found then
      state.accounts_selected = nil
      state.accounts_edit = nil
      state.accounts_form = nil
      state.accounts_confirm_delete = false
    end
  end
  local selected = nil
  for _, a in ipairs(accounts) do
    if a.id == state.accounts_selected then selected = a; break end
  end

  if not state.accounts_edit and not selected then
    add_feedback(advanced, state.accounts_error, state.accounts_notice)
  end
  if #accounts > 0 then
    for _, acc in ipairs(accounts) do
      local btn = Gtk.Button()
      btn:get_style_context():add_class("sig-conn")
      if state.accounts_selected == acc.id then
        btn:get_style_context():add_class("sig-selected")
      end
      btn:set_halign(Gtk.Align.FILL)
      forward_scroll(btn)
      local content = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
      local text_box = Gtk.Box({
        orientation = Gtk.Orientation.VERTICAL,
        spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
      })
      local title = acc.name ~= "" and acc.name or (acc.email ~= "" and acc.email or "Account")
      text_box:pack_start(label(title, "sig-conn-title"), false, false, 0)
      local summary = account_summary(acc)
      if summary ~= "" then
        text_box:pack_start(label(summary, "sig-conn-sub"), false, false, 0)
      end
      content:pack_start(text_box, true, true, 0)
      if acc.calendar_url ~= "" then
        content:pack_end(label("Calendar", "sig-conn-active"), false, false, 0)
      end
      btn:add(content)
      btn.on_clicked = function()
        if state.refreshing then return end
        defer(function()
          state.accounts_selected = acc.id
          state.accounts_edit = nil
          state.accounts_form = nil
          state.accounts_confirm_delete = false
          state.accounts_error = ""
          state.accounts_notice = ""
          schedule_rebuild()
        end)
      end
      advanced:pack_start(btn, false, false, 0)
    end
  end

  local list_actions = button_row()
  list_actions:pack_start(styled_button("Add Account", { "sig-action", "sig-primary" }, function()
    defer(function()
      state.accounts_selected = nil
      state.accounts_edit = "new"
      state.accounts_form = {
        id = "", name = "", email = "",
        calendar_type = "ics", calendar_url = "",
        username = "", password = "",
        imap_host = "", imap_port = "993", imap_username = "",
        imap_password = "", imap_tls = true,
      }
      state.accounts_confirm_delete = false
      state.accounts_error = ""
      state.accounts_notice = ""
      schedule_rebuild()
    end)
  end), false, false, 0)
  if #accounts > 0 or #goa_accounts > 0 then
    list_actions:pack_start(styled_button("Sync Now", nil, function()
      defer(function()
        U.mkdir(S.CACHE .. "/calendar")
        U.spawn_detached(U.shell_quote(S.ROOT .. "/bin/signal-de-calendar") .. " --sync")
        state.accounts_error = ""
        state.accounts_notice = "Syncing accounts in the background…"
        schedule_rebuild()
      end)
    end), false, false, 0)
  end
  advanced:pack_start(list_actions, false, false, 0)

  if state.accounts_edit and state.accounts_form then
    local form = state.accounts_form
    local edit_card = subsection(advanced,
      state.accounts_edit == "new" and "Add account" or "Edit account")
    add_feedback(edit_card, state.accounts_error, "")
    local function entry_row(label_text, key, placeholder, opts)
      opts = opts or {}
      local e = Gtk.Entry()
      e:set_text(tostring(form[key] or ""))
      e:set_placeholder_text(placeholder or "")
      if opts.password then e:set_visibility(false) end
      forward_scroll(e)
      e.on_changed = function(w)
        if state.refreshing then return end
        state.accounts_form[key] = w:get_text()
      end
      edit_card:pack_start(row(label_text, e), false, false, 0)
      return e
    end
    entry_row("Name", "name", "Account name")
    entry_row("Email", "email", "you@example.com")
    edit_card:pack_start(row("Calendar", pill_group({
      { label = "ICS feed", value = "ics" },
      { label = "CalDAV", value = "caldav" },
      { label = "Local file", value = "local" },
    }, form.calendar_type, function(value)
      if state.refreshing then return end
      state.accounts_form.calendar_type = value
      schedule_rebuild()
    end)), false, false, 0)
    local url_placeholder = form.calendar_type == "caldav" and "https://server/caldav/calendar/"
      or (form.calendar_type == "local" and "~/calendar.ics"
        or "https://example.com/calendar.ics")
    entry_row("Calendar URL", "calendar_url", url_placeholder)
    entry_row("Calendar user", "username", "Optional username")
    entry_row("Calendar password", "password",
      "Optional password / app password", { password = true })
    entry_row("Mail server", "imap_host", "imap.example.com (optional)")
    entry_row("Mail port", "imap_port", "993")
    entry_row("Mail user", "imap_username", "Optional — defaults to calendar user")
    entry_row("Mail password", "imap_password",
      "Optional — defaults to calendar password", { password = true })
    edit_card:pack_start(toggle_row("Mail TLS", form.imap_tls ~= false,
      function(value)
        if state.refreshing then return end
        state.accounts_form.imap_tls = value
        schedule_rebuild()
      end), false, false, 0)

    local btns = button_row({ own_line = true })
    btns:pack_start(styled_button("Save Account", { "sig-action", "sig-primary" }, function()
      defer(function()
        local f = state.accounts_form
        if not f then return end
        local name = trimmed(f.name)
        local email = trimmed(f.email)
        local cal_url = trimmed(f.calendar_url)
        local imap_host = trimmed(f.imap_host)
        if name == "" then name = email end
        if name == "" and cal_url == "" and imap_host == "" then
          state.accounts_error = "Enter an account name, calendar URL or mail server"
          schedule_rebuild()
          return
        end
        if cal_url == "" and imap_host == "" then
          state.accounts_error = "Enter a calendar URL or mail server"
          schedule_rebuild()
          return
        end
        local port = tonumber(trimmed(tostring(f.imap_port or ""))) or 993
        if port < 1 or port > 65535 then
          state.accounts_error = "Mail port must be between 1 and 65535"
          schedule_rebuild()
          return
        end
        local list = Cal.load_accounts()
        local id = f.id ~= "" and f.id
          or (tostring(os.time()) .. "-" .. tostring(math.random(100000, 999999)))
        local entry = {
          id = id,
          name = name,
          email = email,
          calendar_type = f.calendar_type or "ics",
          calendar_url = cal_url,
          username = trimmed(f.username or ""),
          password = tostring(f.password or ""),
          imap_host = imap_host,
          imap_port = port,
          imap_username = trimmed(f.imap_username or ""),
          imap_password = tostring(f.imap_password or ""),
          imap_tls = f.imap_tls ~= false,
        }
        local replaced = false
        for i, a in ipairs(list) do
          if a.id == id then
            list[i] = entry
            replaced = true
            break
          end
        end
        if not replaced then list[#list + 1] = entry end
        if not Cal.save_accounts(list) then
          state.accounts_error = "Could not save accounts file"
          schedule_rebuild()
          return
        end
        state.accounts_selected = id
        state.accounts_edit = nil
        state.accounts_form = nil
        state.accounts_error = ""
        state.accounts_notice = "Saved " .. name
        if cal_url ~= "" or imap_host ~= "" then
          U.mkdir(S.CACHE .. "/calendar")
          U.spawn_detached(U.shell_quote(S.ROOT .. "/bin/signal-de-calendar") .. " --sync")
        end
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Cancel", nil, function()
      defer(function()
        state.accounts_edit = nil
        state.accounts_form = nil
        state.accounts_error = ""
        schedule_rebuild()
      end)
    end), false, false, 0)
    edit_card:pack_start(btns, false, false, 0)
    return
  end

  if not selected then return end

  local details = subsection(advanced, "Details")
  add_feedback(details, state.accounts_error, state.accounts_notice)
  local title = selected.name ~= "" and selected.name
    or (selected.email ~= "" and selected.email or "Account")
  details:pack_start(info_row("Account", title), false, false, 0)
  if selected.email ~= "" then
    details:pack_start(info_row("Email", selected.email), false, false, 0)
  end
  local cal_type = selected.calendar_type == "caldav" and "CalDAV"
    or (selected.calendar_type == "local" and "Local ICS file" or "ICS feed")
  details:pack_start(info_row("Calendar",
    selected.calendar_url ~= "" and (cal_type .. " · " .. selected.calendar_url)
      or "Not configured"), false, false, 0)
  details:pack_start(info_row("Mail",
    selected.imap_host ~= "" and
      (selected.imap_host .. ":" .. tostring(selected.imap_port) ..
        (selected.imap_tls and " · TLS" or ""))
      or "Not configured"), false, false, 0)

  if state.accounts_confirm_delete then
    local warn = label("Remove this account from Signal?", "sig-status sig-error")
    details:pack_start(warn, false, false, 0)
    local btns = button_row({ own_line = true })
    btns:pack_start(styled_button("Cancel", nil, function()
      defer(function()
        state.accounts_confirm_delete = false
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Delete Account", { "sig-action", "sig-danger" }, function()
      defer(function()
        local list = Cal.load_accounts()
        local out = {}
        for _, a in ipairs(list) do
          if a.id ~= selected.id then out[#out + 1] = a end
        end
        Cal.save_accounts(out)
        local safe = selected.id:gsub("[^%w_.-]", "_")
        os.remove(Cal.CACHE_DIR .. "/" .. safe .. ".ics")
        state.accounts_selected = nil
        state.accounts_confirm_delete = false
        state.accounts_error = ""
        state.accounts_notice = "Deleted " .. title
        schedule_rebuild()
      end)
    end), false, false, 0)
    details:pack_start(btns, false, false, 0)
  else
    local btns = button_row()
    btns:pack_start(styled_button("Edit", nil, function()
      defer(function()
        state.accounts_edit = selected.id
        state.accounts_form = {
          id = selected.id,
          name = selected.name or "",
          email = selected.email or "",
          calendar_type = selected.calendar_type or "ics",
          calendar_url = selected.calendar_url or "",
          username = selected.username or "",
          password = selected.password or "",
          imap_host = selected.imap_host or "",
          imap_port = tostring(selected.imap_port or 993),
          imap_username = selected.imap_username or "",
          imap_password = selected.imap_password or "",
          imap_tls = selected.imap_tls ~= false,
        }
        state.accounts_confirm_delete = false
        state.accounts_error = ""
        state.accounts_notice = ""
        schedule_rebuild()
      end)
    end), false, false, 0)
    btns:pack_start(styled_button("Delete", { "sig-action", "sig-danger" }, function()
      defer(function()
        state.accounts_confirm_delete = true
        schedule_rebuild()
      end)
    end), false, false, 0)
    details:pack_start(row("Actions", btns), false, false, 0)
  end
end

local function theme_summary(t)
  local function tc(s)
    s = tostring(s or "")
    return s:sub(1, 1):upper() .. s:sub(2)
  end
  local parts = { tc(t.theme_mode), tc(t.appearance) }
  local name = tostring(t.name or "")
  if name ~= "" and name ~= t.theme_mode and name ~= "auto" then
    parts[#parts + 1] = tc(name)
  end
  return table.concat(parts, " · ")
end

local function stop_update_poll()
  if state.update_poll_id then
    pcall(GLib.source_remove, state.update_poll_id)
    state.update_poll_id = nil
  end
end

local function build_about(box)
  local t = state.theme
  local app = card(box, "System")
  app:pack_start(info_row("Version", S.VERSION), false, false, 0)
  app:pack_start(info_row("Session", "Niri " .. require("signal.deps").NIRI_VERSION), false, false, 0)
  app:pack_start(info_row("Theme", theme_summary(t)), false, false, 0)
  app:pack_start(info_row("Accent", t.accent), false, false, 0)
  local passed, total = 0, 0
  for _, a in ipairs(Auto.audit(t)) do
    total = total + 1
    if a.ok then passed = passed + 1 end
  end
  app:pack_start(info_row("Contrast", string.format("%d of %d WCAG %s %s", passed, total, total == 1 and "check" or "checks", total == 1 and "passes" or "pass")), false, false, 0)

  local updates = card(box, "Updates")
  local update_state = Update.reconcile_state() or {}
  local Rec = require("signal.recommended_apps")
  local Choices = require("signal.install_choices")
  local new_ids = Choices.new_app_ids()
  local browser_target = Choices.browser_target()
  local need_browser = browser_target ~= nil and
    Choices.load().browser_integration == nil
  local update_checks = {}
  local browser_check = nil
  local status_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = metrics().spacing })
  local status_key = label("Status", "sig-label")
  status_key:set_size_request(156, -1)
  local initial_info = Update.status_info(update_state)
  local status_value = label(initial_info.text, "sig-value")
  status_value:set_line_wrap(true)
  status_value:set_hexpand(true)
  local function style_update_status(info)
    local sc = status_value:get_style_context()
    for _, cls in ipairs({ "sig-ok", "sig-info", "sig-warn", "sig-error" }) do
      sc:remove_class(cls)
    end
    local cls = info.level == "error" and "sig-error"
      or info.level == "warn" and "sig-warn"
      or info.level == "info" and "sig-info"
      or info.level == "busy" and "sig-info"
      or "sig-ok"
    sc:add_class(cls)
  end
  style_update_status(initial_info)
  status_row:pack_start(status_key, false, false, 0)
  status_row:pack_start(status_value, true, true, 0)
  updates:pack_start(status_row, false, false, 0)
  local update_detail = label(initial_info.detail or "", "sig-help")
  update_detail:set_line_wrap(true)
  update_detail:set_hexpand(true)
  local detail_row = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = metrics().spacing })
  local detail_spacer = label("", "sig-label")
  detail_spacer:set_size_request(156, -1)
  detail_row:pack_start(detail_spacer, false, false, 0)
  detail_row:pack_start(update_detail, true, true, 0)
  detail_row:set_no_show_all(true)
  updates:pack_start(detail_row, false, false, 0)
  local function refresh_update_status(info)
    status_value:set_text(info.text or "")
    style_update_status(info)
    local detail = info.detail or ""
    if detail ~= "" then
      update_detail:set_text(detail)
      UI.reveal(detail_row)
    else
      update_detail:set_text("")
      detail_row:hide()
    end
  end
  local update_actions = button_row()
  local set_update_busy
  local check_btn = styled_button("Check", nil, function()
    local st = Update.reconcile_state() or {}
    if st.phase == "updating" then return end
    Update.spawn_check(true)
    refresh_update_status({ level = "busy", text = "Checking for updates…" })
  end)
  local function save_update_choices()
    if #new_ids == 0 and not browser_check then return true end
    local selected_new = {}
    for _, item in ipairs(update_checks) do
      if item.check:get_active() then
        selected_new[#selected_new + 1] = item.id
      end
    end
    local merged, seen = {}, {}
    for _, id in ipairs(Rec.load_selection() or {}) do
      if not seen[id] then seen[id] = true; merged[#merged + 1] = id end
    end
    for _, id in ipairs(selected_new) do
      if not seen[id] then seen[id] = true; merged[#merged + 1] = id end
    end
    local browser_choice = nil
    if browser_check then browser_choice = browser_check:get_active() end
    return pcall(function()
      Choices.apply_decisions({
        selected = merged,
        shown_new_ids = new_ids,
        browser_integration = browser_choice,
      })
    end)
  end
  local function start_update(passfile)
    local bin = S.ROOT .. "/bin/signal-de-update"
    local command = U.shell_quote(bin)
    if passfile then
      command = "env " .. U.shell_quote("SUDO_ASKPASS=" .. Sudo.ASKPASS) .. " " ..
        U.shell_quote("SIGNAL_SUDO_PASSWORD_FILE=" .. passfile) .. " " .. command
    end
    -- Update.apply owns ~/.cache/signal-de/logs/update.log; keep the wrapper's
    -- own stdout/stderr separate so lines are not duplicated.
    local command_log = S.LOGS .. "/update-command.log"
    U.mkdir(S.LOGS)
    os.remove(command_log)
    local inner = command .. " --apply >> " .. U.shell_quote(command_log) .. " 2>&1"
    U.spawn_detached("sh -c " .. U.shell_quote(inner))
    refresh_update_status({ level = "busy", text = "Updating Signal…" })
    if set_update_busy then set_update_busy(true) end
  end

  -- Inline sudo password prompt: matches Settings cards/entries/buttons and
  -- avoids a separate modal dialog taking focus from the Settings window.
  local auth_box, auth_entry, auth_error
  local function hide_auth()
    if auth_entry then auth_entry:set_text("") end
    if auth_error then auth_error:set_text("") end
    if auth_box then auth_box:hide() end
  end
  local function submit_auth()
    local password = auth_entry:get_text() or ""
    if password == "" then
      auth_error:set_text("Sudo password is required")
      return
    end
    auth_error:set_text("")
    local passfile, err = Sudo.write_password(password)
    if not passfile then
      auth_error:set_text(tostring(err))
      return
    end
    if not Sudo.verify(passfile) then
      Sudo.cleanup()
      auth_entry:set_text("")
      auth_error:set_text("Incorrect sudo password")
      auth_entry:grab_focus()
      return
    end
    hide_auth()
    start_update(passfile)
  end
  local function show_auth()
    auth_entry:set_text("")
    auth_error:set_text("")
    UI.reveal(auth_box)
    auth_entry:grab_focus()
  end

  auth_box = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = metrics().spacing })
  auth_box:set_no_show_all(true)
  auth_entry = Gtk.Entry()
  auth_entry:set_visibility(false)
  auth_entry:set_placeholder_text("Sudo password")
  auth_entry:set_hexpand(true)
  forward_scroll(auth_entry)
  auth_entry.on_activate = function() submit_auth() end
  local auth_cancel = styled_button("Cancel", nil, function() hide_auth() end)
  local auth_continue = styled_button("Continue", { "sig-action", "sig-primary" }, function()
    submit_auth()
  end)
  local auth_controls = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL,
    spacing = metrics().spacing })
  auth_controls:pack_start(auth_entry, true, true, 0)
  auth_controls:pack_start(auth_cancel, false, false, 0)
  auth_controls:pack_start(auth_continue, false, false, 0)
  auth_box:pack_start(row("Sudo password", auth_controls), false, false, 0)
  auth_error = label("", "sig-status sig-error")
  auth_error:set_line_wrap(true)
  auth_box:pack_start(auth_error, false, false, 0)

  local progress_box = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL,
    spacing = metrics().spacing })
  progress_box:set_no_show_all(true)

  local logout_box = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL,
    spacing = metrics().spacing })
  logout_box:set_no_show_all(true)
  local logout_msg = label(
    "Signal updated — log out and back in to use the new session components.",
    "sig-help")
  logout_msg:set_line_wrap(true)
  logout_box:pack_start(logout_msg, false, false, 0)
  local logout_actions = button_row({ own_line = true })
  logout_actions:pack_start(styled_button("Later", nil, function()
    logout_box:hide()
  end), false, false, 0)
  logout_actions:pack_start(styled_button("Log Out", { "sig-action", "sig-primary" }, function()
    local helper = U.which("signal-de-logout") or (S.ROOT .. "/bin/signal-de-logout")
    U.spawn_detached(U.shell_quote(helper))
    logout_box:hide()
  end), false, false, 0)
  logout_box:pack_start(logout_actions, false, false, 0)

  local function render_progress(st)
    local children = progress_box:get_children() or {}
    for _, c in ipairs(children) do c:destroy() end
    local prog = st and st.progress
    local visible = type(prog) == "table" and
      (st.phase == "updating" or st.phase == "error") and
      type(prog.steps) == "table" and #prog.steps > 0
    if not visible then
      progress_box:hide()
      return
    end
    local total = tonumber(prog.total) or #prog.steps
    local running_detail = tostring(prog.progress_detail or "")
    local m = metrics()
    -- Align every step's title column to the longest title so descriptions
    -- and statuses line up (same idea as the terminal step block).
    local title_col = 0
    for _, step in ipairs(prog.steps) do
      title_col = math.max(title_col, measure_text(tostring(step.title or ""), false))
    end
    title_col = math.max(120, title_col + 12)
    local num_w, glyph_w = 50, 16
    for i, step in ipairs(prog.steps) do
      local status = tostring(step.status or "pending")
      local glyph, glyph_class, title_class = "○", "sig-help", "sig-help"
      if status == "done" then
        glyph, glyph_class, title_class = "✓", "sig-status", "sig-value"
      elseif status == "failed" then
        glyph, glyph_class, title_class = "✗", "sig-status sig-error", "sig-status sig-error"
      elseif status == "running" then
        glyph, glyph_class, title_class = "●", "sig-conn-active", "sig-conn-title"
      end
      local line = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL,
        spacing = m.spacing })
      local num = label(string.format("%02d/%02d", i, total), "sig-help")
      num:set_size_request(num_w, -1)
      local g = label(glyph, glyph_class)
      g:set_size_request(glyph_w, -1)
      local title = label(tostring(step.title or ""), title_class)
      title:set_size_request(title_col, -1)
      title:set_ellipsize(Pango.EllipsizeMode.END)
      line:pack_start(num, false, false, 0)
      line:pack_start(g, false, false, 0)
      line:pack_start(title, false, false, 0)
      progress_box:pack_start(line, false, false, 0)

      local detail_text = ""
      if status == "running" and running_detail ~= "" then
        detail_text = running_detail
      elseif status == "done" or status == "failed" then
        detail_text = tostring(step.summary or "")
      else
        detail_text = tostring(step.detail or "")
      end
      if detail_text ~= "" then
        local detail = label(detail_text,
          status == "failed" and "sig-status sig-error" or "sig-help")
        detail:set_hexpand(true)
        detail:set_line_wrap(true)
        detail:set_margin_start(num_w + glyph_w + 2 * m.spacing)
        progress_box:pack_start(detail, false, false, 0)
      end
    end
    UI.reveal(progress_box)
  end

  local update_btn = styled_button("Update", { "sig-action", "sig-primary" }, function()
    local st = Update.reconcile_state() or {}
    if st.phase == "updating" then return end
    local ok, err = save_update_choices()
    if not ok then
      set_status("Could not save update choices: " .. tostring(err), true)
      return
    end
    if os.execute("sudo -n true 2>/dev/null") == true then
      hide_auth()
      start_update(nil)
    else
      show_auth()
    end
  end)
  update_actions:pack_start(check_btn, false, false, 0)
  update_actions:pack_start(update_btn, false, false, 0)
  local update_actions_row = row("Actions", update_actions)
  update_actions_row:set_no_show_all(true)
  updates:pack_start(update_actions_row, false, false, 0)
  set_update_busy = function(busy)
    check_btn:set_sensitive(not busy)
    update_btn:set_sensitive(not busy)
    if busy then
      if auth_box then auth_box:hide() end
      update_actions_row:hide()
    else
      UI.reveal(update_actions_row)
    end
  end
  set_update_busy(update_state.phase == "updating")
  updates:pack_start(auth_box, false, false, 0)
  updates:pack_start(progress_box, false, false, 0)
  updates:pack_start(logout_box, false, false, 0)
  if #new_ids > 0 or need_browser then
    updates:pack_start(label("Choices", "sig-section"), false, false, 0)
    if #new_ids > 0 then
      updates:pack_start(label("New recommended applications", "sig-label"), false, false, 0)
      for _, id in ipairs(new_ids) do
        local app = Rec.BY_ID[id]
        if app then
          local check = Gtk.CheckButton()
          local detail = app.detail and app.detail ~= "" and (" — " .. app.detail) or ""
          check:set_label(app.name .. detail)
          check:set_active(true)
          check:set_halign(Gtk.Align.START)
          updates:pack_start(check, false, false, 0)
          update_checks[#update_checks + 1] = { id = id, check = check }
        end
      end
    end
    if need_browser then
      local check = Gtk.CheckButton()
      check:set_label("Integrate " .. browser_target .. " (theme and media controls)")
      check:set_active(true)
      check:set_halign(Gtk.Align.START)
      updates:pack_start(check, false, false, 0)
      browser_check = check
    end
  end
  render_progress(update_state)
  if update_state.phase == "done" and update_state.needs_logout and
     update_state.updated_at and state.update_prompted ~= update_state.updated_at then
    state.update_prompted = update_state.updated_at
    UI.reveal(logout_box)
  end

  stop_update_poll()
  state.update_poll_id = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 700, function()
    if not state.window or state.page ~= "about" then
      state.update_poll_id = nil
      return false
    end
    local st = Update.reconcile_state() or {}
    refresh_update_status(Update.status_info(st))
    local is_busy = st.phase == "updating"
    set_update_busy(is_busy)
    render_progress(st)
    if st.phase == "done" and st.needs_logout and st.updated_at and
       state.update_prompted ~= st.updated_at then
      state.update_prompted = st.updated_at
      UI.reveal(logout_box)
    end
    return true
  end)
  Update.maybe_background_check()

  local paths = card(box, "Paths")
  paths:pack_start(info_row("Project", S.ROOT), false, false, 0)
  paths:pack_start(info_row("Theme config", T.conf_path()), false, false, 0)
  paths:pack_start(info_row("Auto palette", Auto.AUTO_FILE), false, false, 0)
  paths:pack_start(info_row("Logs", S.LOGS), false, false, 0)

  local gen = card(box, "Generated configs")
  gen:pack_start(info_row("Apps", "Niri, Waybar, Fuzzel, Mako, Alacritty, Firefox, GTK 3/4"), false, false, 0)
  gen:pack_start(info_row("Defaults", "Standard XDG MIME associations + Signal terminal preference"), false, false, 0)
  gen:pack_start(info_row("Shortcuts", "[super] tap/type launcher · [super+p] settings · [super+t] terminal"), false, false, 0)

  if os.getenv("SIGNAL_SETTINGS_SMOKE_UPDATE_UI") == "1" then
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 20, function()
      show_auth()
      local auth_visible = auth_box:get_visible() and auth_entry:get_visible()
      render_progress({
        phase = "updating",
        progress = {
          total = 3,
          progress_detail = "compiling niri",
          steps = {
            { title = "Fetch core dependencies", detail = "download sources", status = "done", summary = "sources ready" },
            { title = "Install and build", detail = "build apps", status = "running" },
            { title = "Reload desktop", detail = "validate config", status = "pending" },
          },
        },
      })
      local progress_visible = progress_box:get_visible()
      local progress_descriptions = 0
      local title_widths = {}
      for _, child in ipairs(progress_box:get_children() or {}) do
        local ok_text, text = pcall(function() return child:get_text() end)
        if ok_text then
          if child:get_visible() and text ~= "" then
            progress_descriptions = progress_descriptions + 1
          end
        else
          local ok_kids, kids = pcall(function() return child:get_children() end)
          if ok_kids and #kids == 3 then
            local w = kids[3]:get_size_request()
            if w and w > 0 then title_widths[#title_widths + 1] = w end
          end
        end
      end
      local titles_aligned = #title_widths > 0
      for _, w in ipairs(title_widths) do
        if w ~= title_widths[1] then titles_aligned = false; break end
      end
      UI.reveal(logout_box)
      local logout_visible = logout_box:get_visible()
      set_update_busy(true)
      local actions_hidden = not update_actions_row:get_visible()
      set_update_busy(false)
      local actions_shown = update_actions_row:get_visible()
      refresh_update_status({
        level = "warn", text = "Rebuild needed",
        detail = "local checkout has 1 commit since the installed build",
      })
      local detail_visible = detail_row:get_visible() and update_detail:get_visible() and
        update_detail:get_text() ~= ""
      refresh_update_status({ level = "ok", text = "Up to date" })
      local detail_hidden = not detail_row:get_visible()
      io.stdout:write("smoke-update-ui: auth=" .. tostring(auth_visible) ..
        " progress=" .. tostring(progress_visible) ..
        " logout=" .. tostring(logout_visible) ..
        " actions_hidden=" .. tostring(actions_hidden) ..
        " actions_shown=" .. tostring(actions_shown) ..
        " detail=" .. tostring(detail_visible) ..
        " detail_hidden=" .. tostring(detail_hidden) ..
        " progress_descriptions=" .. tostring(progress_descriptions) ..
        " titles_aligned=" .. tostring(titles_aligned) .. "\n")
      io.stdout:flush()
      return false
    end)
  end
end

local function rebuild_content()
  if not state.content_box then return end
  if os.getenv("SIGNAL_SETTINGS_DEBUG") then io.stderr:write("rebuild_content start\n") end
  if state.profile_flush then
    local flush = state.profile_flush
    state.profile_flush = nil
    pcall(flush)
  end
  local scroll_pos = state.restore_scroll
  local force_scroll = scroll_pos ~= nil
  if scroll_pos == nil and state.scroll_window then
    scroll_pos = state.scroll_window:get_vadjustment():get_value()
  end
  state.restore_scroll = nil
  scroll_pos = tonumber(scroll_pos) or 0
  state.scale_seq = state.scale_seq + 1
  stop_update_poll()
  if state.bluetooth_poll_id then
    pcall(GLib.source_remove, state.bluetooth_poll_id)
    state.bluetooth_poll_id = nil
  end
  state.wp_deck = nil
  local children = state.content_box:get_children() or {}
  for _, child in ipairs(children) do
    child:destroy()
  end
  state.refreshing = true
  state.stepper_widgets = {}
  state.pickers = {}
  state.theme = T.load()
  state.raw = T.load_raw()
  update_css()
  if state.page == "about" then
    build_about(state.content_box)
  elseif state.page == "datetime" then
    build_datetime(state.content_box)
  elseif state.page == "applications" then
    build_applications(state.content_box)
  elseif state.page == "network" then
    build_network(state.content_box)
  elseif state.page == "bluetooth" then
    build_bluetooth(state.content_box)
  elseif state.page == "accounts" then
    build_accounts(state.content_box)
  elseif state.page == "windows" then
    build_windows(state.content_box)
  elseif state.page == "lockscreen" or state.page == "screenlocks" then
    build_lockscreen(state.content_box)
  elseif state.page == "notifications" then
    build_notifications(state.content_box)
  elseif state.page == "power" then
    build_power(state.content_box)
  elseif state.page == "display" then
    build_display(state.content_box)
  else
    build_appearance(state.content_box)
  end
  for i, item in ipairs(SIDEBAR) do
    local btn = state.sidebar_buttons[i]
    if btn then btn:set_active(i == state.sidebar_index) end
  end
  state.refreshing = false
  state.content_box:show_all()
  if state.status_label then
    state.status_label:set_text(state.status)
    local sc = state.status_label:get_style_context()
    if state.status_error then sc:add_class("sig-error") else sc:remove_class("sig-error") end
  end
  if scroll_pos > 0 or force_scroll then
    GLib.idle_add(GLib.PRIORITY_DEFAULT, function()
      if state.scroll_window then
        local adj = state.scroll_window:get_vadjustment()
        local maxv = math.max(0, adj:get_upper() - adj:get_page_size())
        adj:set_value(math.min(scroll_pos, maxv))
      end
      return false
    end)
  end
end

function rebuild_all()
  if not state.window then return end
  rebuild_content()
end

-- ---------------------------------------------------------------------------
-- Application
-- ---------------------------------------------------------------------------

-- The running Niri keeps signal-de-settings focused while the pointer travels over
-- other windows (see patches/niri-26.04-opacity-fade.patch), so focus-out then
-- only happens on clicks/keyboard focus changes. On an older running Niri,
-- focus-follows-mouse would send focus-out merely on hover; don't auto-close in
-- that case until the new compositor is installed and the session restarted.
local niri_focus_rule_cache = nil
local function running_niri_keeps_hover_focus()
  if niri_focus_rule_cache ~= nil then return niri_focus_rule_cache end
  niri_focus_rule_cache = false
  local p = io.popen("pgrep -x niri-sde 2>/dev/null")
  if not p then return false end
  local pids = {}
  for line in p:lines() do
    if line:match("^%d+$") then pids[#pids + 1] = line end
  end
  p:close()
  for _, pid in ipairs(pids) do
    if U.run("grep -aq signal-focus-rule " .. U.shell_quote("/proc/" .. pid .. "/exe"),
             { log = "/dev/null" }) then
      niri_focus_rule_cache = true
      return true
    end
  end
  return false
end

function M.run(args)
  local smoke = false
  local smoke_headless = false
  local smoke_selector = false
  local smoke_spin = false
  local requested_page = nil
  for _, a in ipairs(args or {}) do
    if a == "--smoke-test" then smoke = true
    elseif a == "--smoke-headless" then smoke = true; smoke_headless = true
    elseif a == "--smoke-selector" then smoke = true; smoke_selector = true
    elseif a == "--smoke-spin" then smoke = true; smoke_spin = true
    elseif a == "about" or a == "applications" or a == "network" or a == "bluetooth"
      or a == "accounts" or a == "account" or a == "datetime" or a == "appearance"
      or a == "theme" or a == "windows" or a == "lockscreen" or a == "screenlocks"
      or a == "notifications" or a == "power" or a == "display" then
      local page = (a == "theme" and "appearance") or (a == "account" and "accounts") or a
      if page == "screenlocks" then page = "lockscreen" end
      state.page = page
      requested_page = state.page
    elseif a == "--help" or a == "-h" then
      print("Usage: signal-de-settings [about|account|theme|windows|datetime|lockscreen|notifications|applications|display|network|bluetooth|power|--smoke-test|--smoke-headless]")
      print("  Opens the GTK3 Signal Settings window (About, Account, Theme, Windows, Date & time, Lockscreen, Notifications, Applications, Display, Network, Bluetooth, Power).")
      return
    end
  end
  if requested_page then
    U.mkdir(S.CACHE)
    U.write(S.CACHE .. "/settings-page-request", requested_page .. "\n")
  end

  local ui_state_path = S.CACHE .. "/settings-state"
  local function load_ui_state()
    local text = U.read(ui_state_path)
    if not text then return nil, 0 end
    local page, scroll = text:match("^%s*([%w_]+)%s*\n?%s*(%d*)")
    return page, tonumber(scroll) or 0
  end
  local function save_ui_state(page, scroll)
    if not page or not sidebar_index_for(page) then return end
    U.mkdir(S.CACHE)
    pcall(U.write, ui_state_path,
      tostring(page) .. "\n" .. tostring(math.max(0, math.floor(tonumber(scroll) or 0))) .. "\n")
  end
  -- Reopen the last section unless this launch explicitly requested one.
  if not requested_page then
    local saved_page, saved_scroll = load_ui_state()
    if saved_page and sidebar_index_for(saved_page) then
      state.page = saved_page
      state.sidebar_index = sidebar_index_for(saved_page)
      state.restore_scroll = saved_scroll
    end
  end

  GLib.set_prgname("signal-de-settings")
  GLib.set_application_name("Signal Settings")
  Gtk.init(nil, nil)
  state.theme = T.load()
  state.raw = T.load_raw()
  state.original_raw = state.raw
  state.original_conf_text = U.read(T.conf_path())
  state.touched_settings = {}
  state.pending_changes = {}
  state.pending_apply = nil
  state.pending_anon = 0
  state.avatar_changed = false
  state.avatar_backup = nil
  state.sidebar_index = sidebar_index_for(state.page)
  state.provider = Gtk.CssProvider()
  local ok_provider, err_provider = pcall(function()
    if Gtk.STYLE_PROVIDER_PRIORITY_USER then
      Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), state.provider,
        Gtk.STYLE_PROVIDER_PRIORITY_USER)
    else
      Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), state.provider,
        Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    end
  end)
  if not ok_provider then io.stderr:write("signal-de-settings: CSS provider: " .. tostring(err_provider) .. "\n") end

  -- Gtk.Application gives single-instance behavior: launching Settings again
  -- activates and focuses the existing window instead of opening another.
  local app_id = os.getenv("SIGNAL_SETTINGS_APP_ID") or "org.signal.Settings"
  local app = Gtk.Application({ application_id = app_id })
  local isolated_ui = os.getenv("SIGNAL_SETTINGS_APP_ID") ~= nil or smoke
  UI.on_close(function()
    if state.window then state.window:destroy() end
    pcall(function() app:quit() end)
  end)
  function app.on_activate()
    if state.window then
      local req_path = S.CACHE .. "/settings-page-request"
      local req = U.read(req_path)
      if req then
        os.remove(req_path)
        req = req:match("^%s*(%w+)%s*$")
        if req and sidebar_index_for(req) then
          state.page = req
          state.sidebar_index = sidebar_index_for(req)
          state.restore_scroll = 0
          rebuild_content()
        end
      end
      state.window:present()
      return
    end
    if not isolated_ui then UI.acquire("settings") end
    os.remove(S.CACHE .. "/settings-page-request")

    -- Compact default width; the sidebar has a fixed content-derived width
    -- and the right pane grows/shrinks with the window.
    local MIN_WIDTH = 760
    local DEFAULT_WIDTH = 1024
    local DEFAULT_HEIGHT = 820
    local win = Gtk.Window({ title = "Signal Settings", default_width = DEFAULT_WIDTH,
      default_height = DEFAULT_HEIGHT })
    win:set_size_request(MIN_WIDTH, -1)
    win:set_title("Signal Settings")
    win:set_application(app)
    state.window = win

    -- Capture wheel events before they reach inputs: scrolling always moves
    -- the main Settings pane. Only a focused scale under the pointer is
    -- allowed to handle the wheel itself (after the user clicked it).
    local scroll_ctl = Gtk.EventControllerScroll.new(win, Gtk.EventControllerScrollFlags.VERTICAL)
    scroll_ctl:set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
    scroll_ctl.on_scroll = function(_, dx, dy)
      local adj = state.scroll_window and state.scroll_window:get_vadjustment()
      if not adj then return true end
      local focus = win:get_focus()
      if focus and state.scroll_focus_widgets[focus] and state.hover_scroll_widget == focus then
        return false
      end
      local delta = tonumber(dy) or 0
      if delta ~= 0 then
        local spacing_num = tonumber(state.theme.spacing) or 10
        local padding_num = tonumber(state.theme.padding) or 10
        local step = 3 * (spacing_num + padding_num)
        local maxv = math.max(0, adj:get_upper() - adj:get_page_size())
        local nv = math.max(0, math.min(maxv, adj:get_value() + delta * step))
        if nv ~= adj:get_value() then adj:set_value(nv) end
      end
      return true
    end
    state.scroll_controller = scroll_ctl

    -- Settings applies changes live and behaves like Signal's other screens:
    -- no titlebar close button; Escape or clicking outside closes it.
    local hb = Gtk.HeaderBar({ show_close_button = false })
    local title = label("Signal Settings", "sig-title")
    title:set_xalign(0.5)
    hb:set_custom_title(title)
    -- Drag the floating window by its title bar (the custom title would
    -- otherwise sit on top of the headerbar's default drag area).
    hb.on_button_press_event = function(_, event)
      if event.button == 1 then
        local ok = pcall(function()
          win:begin_move_drag(1, event.x_root, event.y_root, event.time)
        end)
        if ok then return true end
      end
      return false
    end
    state.header = hb
    win:set_titlebar(hb)
    win:set_title("Signal Settings")

    local root = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 0 })
    root:set_hexpand(true)
    win:add(root)

    local main = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = 0 })
    main:set_hexpand(true)
    main:set_vexpand(true)
    root:pack_start(main, true, true, 0)

    local wm = metrics()
    local side = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = wm.spacing })
    side:set_hexpand(false)
    side:get_style_context():add_class("sig-sidebar")
    side:set_size_request(sidebar_width(wm), -1)
    local sidebar_gutter = wm.window_pad + wm.spacing
    side:set_margin_start(0); side:set_margin_end(0)
    side:set_margin_top(sidebar_gutter); side:set_margin_bottom(0)
    state.sidebar_buttons = {}
    for i, item in ipairs(SIDEBAR) do
      local btn = Gtk.ToggleButton()
      btn:get_style_context():add_class("sig-nav")
      btn:set_halign(Gtk.Align.FILL)
      local nav_label = Gtk.Label({ label = item.label })
      nav_label:set_xalign(0)
      nav_label:set_halign(Gtk.Align.FILL)
      btn:add(nav_label)
      local nav_margin = math.max(0, sidebar_gutter - wm.button_pad)
      btn:set_margin_start(nav_margin); btn:set_margin_end(nav_margin)
      btn.on_toggled = function(b)
        if state.refreshing then return end
        if not b:get_active() then return end
        state.page = item.id
        state.sidebar_index = i
        schedule_rebuild()
      end
      side:pack_start(btn, false, false, 0)
      state.sidebar_buttons[i] = btn
    end
    main:pack_start(side, false, false, 0)

    local scroll = Gtk.ScrolledWindow()
    -- Always reserve the scrollbar gutter so every Settings page (Appearance,
    -- Applications, About) keeps the exact same right-pane width.
    scroll:set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.ALWAYS)
    -- Allocate a dedicated gutter instead of overlaying the scrollbar on cards.
    pcall(function() scroll:set_overlay_scrolling(false) end)
    scroll:set_hexpand(true)
    scroll:set_vexpand(true)
    local section_gap = wm.window_pad + wm.spacing
    scroll:set_margin_start(section_gap); scroll:set_margin_end(wm.scroll_inset)
    scroll:set_margin_top(wm.spacing); scroll:set_margin_bottom(wm.spacing)
    state.scroll_window = scroll
    state.content_box = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = wm.spacing })
    state.content_box:set_hexpand(true)
    -- Scrollbar center aligns under the close button; cards stay a compact
    -- Spacing in from the scrollbar so the main pane is slightly narrower and
    -- outer window padding remains uniform.
    state.content_box:set_margin_end(wm.spacing)
    scroll:add(state.content_box)
    main:pack_start(scroll, true, true, 0)

    local footer = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = wm.spacing })
    footer:set_margin_start(wm.window_pad + wm.spacing)
    footer:set_margin_end(wm.window_pad)
    footer:set_margin_bottom(wm.spacing)
    local footer_label = label(" ", "sig-footer")
    footer_label:set_xalign(0)
    footer_label:set_margin_top(wm.padding)
    footer_label:set_margin_bottom(wm.window_pad)
    footer:pack_start(footer_label, true, true, 0)
    -- Apply button sits across from the change counter. It keeps its layout
    -- slot reserved so the footer never grows/shrinks as changes come and go:
    -- hidden state is opacity + insensitive, not a visibility toggle.
    local reset_btn = styled_button("Reset", { "sig-action" }, reset_pending)
    reset_btn:set_margin_top(wm.padding)
    reset_btn:set_margin_bottom(wm.window_pad)
    reset_btn:set_opacity(0)
    reset_btn:set_sensitive(false)
    footer:pack_end(reset_btn, false, false, 0)
    local apply_btn = styled_button("Apply Now", { "sig-action", "sig-primary" }, flush_pending)
    apply_btn:set_margin_top(wm.padding)
    apply_btn:set_margin_bottom(wm.window_pad)
    apply_btn:set_opacity(0)
    apply_btn:set_sensitive(false)
    footer:pack_end(apply_btn, false, false, 0)
    root:pack_end(footer, false, false, 0)
    state.footer = footer
    state.footer_label = footer_label
    state.apply_button = apply_btn
    state.reset_button = reset_btn

    local function other_dialog_visible()
      local ok, wins = pcall(function() return Gtk.Window.list_toplevels() end)
      if not ok or not wins then return false end
      for _, w in ipairs(wins) do
        -- LGI boxes Gtk.WindowType, so compare its string form instead of the
        -- enum value (== against Gtk.WindowType.TOPLEVEL is always false).
        if w ~= state.window and w:get_visible() and
           tostring(w:get_window_type()) == "TOPLEVEL" then
          return true
        end
      end
      for _, p in ipairs(state.pickers or {}) do
        if p.popover and p.popover:get_visible() then return true end
      end
      return false
    end

    local function schedule_close_from_outside()
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 120, function()
        if not state.window or not state.window:get_visible() then return false end
        if state.window.is_active then return false end
        if state.external_picker then return false end
        if other_dialog_visible() then return false end
        state.window:destroy()
        return false
      end)
    end

    win.on_key_press_event = function(_, event)
      if event.keyval == Gdk.KEY_Escape then
        for _, p in ipairs(state.pickers or {}) do
          if p.popover and p.popover:get_visible() then
            p.popover:popdown()
            return true
          end
        end
        if state.external_picker then return true end
        if state.window then state.window:destroy() end
        return true
      end
      if state.page == "appearance" and state.wp_deck then

        local focus = win:get_focus()
        if focus == nil or focus == state.wp_deck.area then
          if state.wp_deck.handle_key(event.keyval) then return true end
        end
      end
      return false
    end

    win.on_focus_out_event = function()
      local focus_model = (state.raw and state.raw.focus_model) or "follow"
      if focus_model == "follow" and not running_niri_keeps_hover_focus() then
        return false
      end
      schedule_close_from_outside()
      return false
    end

    win.on_focus_in_event = function()
      local raw_now = T.load_raw()
      if state.raw and raw_now.wallpaper ~= state.raw.wallpaper then
        defer(function()
          if not state.window then return end
          state.theme = T.load()
          state.raw = T.load_raw()
          update_css()
          rebuild_all()
        end)
      end
      if state.page == "accounts" and not state.accounts_edit then
        local ok_sig, sig = pcall(function() return OA.account_signature() end)
        if ok_sig and sig ~= state.accounts_goa_sig then
          state.accounts_goa_sig = sig
          defer(function()
            if state.window then schedule_rebuild() end
          end)
        end
      end
      return false
    end

    win.on_destroy = function()
      local scroll_pos = 0
      if state.scroll_window then
        local adj = state.scroll_window:get_vadjustment()
        if adj then scroll_pos = adj:get_value() or 0 end
      end
      save_ui_state(state.page, scroll_pos)
      if state.profile_flush then
        local flush = state.profile_flush
        state.profile_flush = nil
        pcall(flush)
      end
      local pending = state.pending_apply
      state.pending_apply = nil
      state.pending_changes = {}
      state.pending_anon = 0
      stop_update_poll()
      if state.bluetooth_poll_id then
        pcall(GLib.source_remove, state.bluetooth_poll_id)
        state.bluetooth_poll_id = nil
      end
      state.scale_seq = state.scale_seq + 1
      if not isolated_ui then UI.release("settings") end
      -- Clear window state before flushing so deferred refresh callbacks never
      -- touch widgets that are being destroyed; apply the coalesced changes once.
      state.window = nil
      state.content_box = nil
      state.scroll_window = nil
      state.status_label = nil
      state.header = nil
      state.sidebar_buttons = {}
      state.stepper_widgets = {}
      state.wp_deck = nil
      state.scroll_controller = nil
      state.scroll_focus_widgets = {}
      state.hover_scroll_widget = nil
      state.profile_flush = nil
      state.footer = nil
      state.footer_label = nil
      state.apply_button = nil
      state.reset_button = nil
      state.original_conf_text = nil
      state.touched_settings = {}
      state.external_picker = false
      if pending then apply_now(pending) end
    end

    rebuild_all()
    if not smoke_headless then win:show_all() end

    local picker_debug = os.getenv("SIGNAL_SETTINGS_OPEN_PICKER")
    if picker_debug then
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 350, function()
        local idx = tonumber(picker_debug) or 1
        local p = state.pickers and state.pickers[idx]
        if p then
          p.popover:popup()
          local q = os.getenv("SIGNAL_SETTINGS_PICKER_QUERY")
          if q and q ~= "" then p.search:set_text(q) end
        end
        return false
      end)
    end

    if os.getenv("SIGNAL_SETTINGS_SMOKE_BUTTON_UI") == "1" then
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 20, function()
        local function has_class(w, class)
          local ok, sc = pcall(function() return w:get_style_context() end)
          if not ok or not sc then return false end
          local ok_has, res = pcall(function() return sc:has_class(class) end)
          return ok_has and res == true
        end
        local function parent_of(w)
          local ok, p = pcall(function() return w:get_parent() end)
          if ok then return p end
          return nil
        end
        local function align_name(w)
          local ok, a = pcall(function() return w:get_halign() end)
          return ok and tostring(a) or ""
        end
        local function is_hbox(w)
          local ok, o = pcall(function() return w:get_orientation() end)
          return ok and tostring(o):find("HORIZONTAL", 1, true) ~= nil
        end
        local function is_stepper_button(w)
          return parent_of(w) and has_class(parent_of(w), "sig-stepper") and
            pcall(function() w:get_label() end)
        end
        local function pack_type_is(parent, child, want)
          local ok, r1, r2, r3, r4 = pcall(function()
            return parent:query_child_packing(child)
          end)
          if not ok then return false end
          for _, v in ipairs({ r1, r2, r3, r4 }) do
            if tostring(v):find(want, 1, true) then return true end
          end
          return false
        end
        local function is_left_aligned(btn)
          local parent = parent_of(btn)
          if not parent then return true end
          local align = align_name(btn)
          if align:find("END", 1, true) then return false end
          if not is_hbox(parent) then return true end
          if align_name(parent):find("END", 1, true) then return false end
          if pack_type_is(parent, btn, "END") then return false end
          return true
        end
        local function margin_value(w, method)
          local ok, v = pcall(function() return w[method](w) end)
          if ok then return tonumber(v) or 0 end
          return 0
        end
        local total, bad = 0, 0
        local sections, misgrouped = 0, 0
        local pickers, stretched = 0, 0
        local toggles, onoff_pills = 0, 0
        local function visit(w)
          if has_class(w, "sig-toggle") then toggles = toggles + 1 end
          if has_class(w, "sig-pill") then
            local ok_l, text = pcall(function() return w:get_label() end)
            if ok_l and (text == "On" or text == "Off") then
              onoff_pills = onoff_pills + 1
            end
          end
          local actual = has_class(w, "sig-action") or has_class(w, "sig-pill") or
            is_stepper_button(w)
          if actual then
            total = total + 1
            -- The footer Reset/Apply buttons are intentionally right-aligned
            -- across from the change counter, so they are exempt.
            if w ~= state.apply_button and w ~= state.reset_button
               and not is_left_aligned(w) then
              bad = bad + 1
            end
          end
          if has_class(w, "sig-subsection") then
            sections = sections + 1
            local wrapper = parent_of(w)
            local top = wrapper and margin_value(wrapper, "get_margin_top") or 0
            local bottom = margin_value(w, "get_margin_bottom")
            if top <= bottom or bottom <= 0 then misgrouped = misgrouped + 1 end
          end
          if has_class(w, "sig-picker") then
            pickers = pickers + 1
            local align = align_name(w)
            local ok_req, label_w = pcall(function()
              local child = w:get_child()
              return child and child:get_size_request() or 0
            end)
            if align:find("FILL", 1, true) or not align:find("START", 1, true) or
               not ok_req or (tonumber(label_w) or 0) <= 0 then
              stretched = stretched + 1
            end
          end
          local ok, children = pcall(function() return w:get_children() end)
          if not ok or not children then
            local ok_child, child = pcall(function() return w:get_child() end)
            if ok_child and child then children = { child } else children = {} end
          end
          for _, child in ipairs(children) do
            if child ~= w then visit(child) end
          end
        end
        if state.window then visit(state.window) end
        io.stdout:write("smoke-button-ui: buttons=" .. tostring(total) ..
          " misaligned=" .. tostring(bad) .. "\n")
        io.stdout:write("smoke-subsection-ui: subsections=" .. tostring(sections) ..
          " misgrouped=" .. tostring(misgrouped) .. "\n")
        io.stdout:write("smoke-picker-ui: pickers=" .. tostring(pickers) ..
          " stretched=" .. tostring(stretched) .. "\n")
        io.stdout:write("smoke-toggle-ui: toggles=" .. tostring(toggles) ..
          " onoff_pills=" .. tostring(onoff_pills) .. "\n")
        io.stdout:flush()
        return false
      end)
    end

    if smoke_spin then
      local count = tonumber(os.getenv("SIGNAL_SETTINGS_SPIN_STEPS") or "1")
      local step = 0
      local function tick()
        step = step + 1
        local st = state.stepper_widgets and state.stepper_widgets[1]
        if not st then return end
        io.stderr:write("smoke-spin step " .. step .. ": initial=" .. tostring(st.get()) ..
          " raw=" .. tostring(state.raw.font_size) .. "\n")
        st.step(1)
        if step < count then
          GLib.timeout_add(GLib.PRIORITY_DEFAULT, 400, function() tick(); return false end)
        end
      end
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, function() tick(); return false end)
    end
    if smoke then
      local ms = smoke_headless and 100 or
        (smoke_selector and 1000 or
          (smoke_spin and (600 + 450 * (tonumber(os.getenv("SIGNAL_SETTINGS_SPIN_STEPS")) or 1)) or 700))
      local hold = tonumber(os.getenv("SIGNAL_SETTINGS_SMOKE_HOLD_MS") or "")
      if hold and hold > ms then ms = hold end
      GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, function()
        if state.window then state.window:destroy() end
        return false
      end)
    end
  end
  app:run({})
  return true
end

return M
