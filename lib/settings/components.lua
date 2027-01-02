-- Reusable GTK3 Settings components.
--
-- Every Settings page builds its cards, option entries/groups, conditional
-- groups, selectable action cards, toggle cards, and expandable rows through
-- this module so layout, spacing, styling classes, and interaction semantics
-- stay consistent. Visual values come from the configured theme metrics.
local lgi = require("lgi")
local Gtk = lgi.require("Gtk", "3.0")
local Gdk = lgi.require("Gdk", "3.0")
local GLib = lgi.require("GLib", "2.0")
local Pango = lgi.require("Pango", "1.0")

local Auto = require("signal.autotheme")
local UIKit = require("signal.uikit")

local M = {}

local env = {}

function M.configure(opts)
  for k, v in pairs(opts or {}) do env[k] = v end
end

local function metrics() return env.metrics() end
local function state() return env.state end
local function label(text, class) return env.label(text, class) end
local function defer(fn) return env.defer(fn) end
local function forward_scroll(widget) return env.forward_scroll(widget) end
local function is_refreshing() return env.is_refreshing and env.is_refreshing() or false end

-- ---------------------------------------------------------------------------
-- Basic entries and swatches
-- ---------------------------------------------------------------------------

function M.label(text, class)
  return label(text, class)
end

function M.swatch(hex, w, h)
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

-- ---------------------------------------------------------------------------
-- Sections, subsections, and sub-subsections
-- ---------------------------------------------------------------------------

function M.card(parent, title)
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
  if parent then parent:pack_start(c, false, false, 0) end
  return body
end

M.section = M.card

function M.subsection(parent, title, opts)
  opts = opts or {}
  local m = metrics()
  local heading_gap = math.max(2, math.floor(m.spacing / 2 + 0.5))
  local section_gap = math.max(m.spacing, heading_gap + 2)
  local wrap = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = 0 })
  if not opts.flush then wrap:set_margin_top(section_gap) end
  local heading = label(title, "sig-subsection")
  heading:set_margin_bottom(heading_gap)
  wrap:pack_start(heading, false, false, 0)
  local body = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  wrap:pack_start(body, false, false, 0)
  if parent then parent:pack_start(wrap, false, false, 0) end
  return body
end

function M.subsubsection(parent, title, opts)
  opts = opts or {}
  local body = M.subsection(parent, title, opts)
  if body and body.get_parent and body:get_parent() then
    local wrap = body:get_parent()
    local heading = wrap:get_children() and wrap:get_children()[1]
    if heading and heading.get_style_context then
      heading:get_style_context():add_class("sig-subsubsection")
    end
  end
  return body
end

-- ---------------------------------------------------------------------------
-- Option entries and groups
-- ---------------------------------------------------------------------------

-- Settings rows place the label column on the left and the control on the
-- right, separated by twice the theme spacing. Every page uses M.row (directly
-- or via option/entry/toggle/setting/stepper rows) so this gap stays uniform.
local function row_spacing(m)
  return m.row_spacing or math.floor(m.spacing * 2 + 0.5)
end

function M.row(label_text, widget)
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = row_spacing(m) })
  local l = label(label_text, "sig-label")
  l:set_size_request(156, -1)
  box:pack_start(l, false, false, 0)
  if widget then
    if widget.set_hexpand then widget:set_hexpand(true) end
    box:pack_start(widget, true, true, 0)
  end
  return box
end

function M.info_row(label_text, value, class)
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = row_spacing(m) })
  local l = label(label_text, "sig-label")
  l:set_size_request(156, -1)
  box:pack_start(l, false, false, 0)
  local v = label(tostring(value), class or "sig-value")
  v:set_line_wrap(true)
  v:set_hexpand(true)
  box:pack_start(v, true, true, 0)
  return box
end

function M.button_row(opts)
  opts = opts or {}
  local m = metrics()
  local box = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  box:set_halign(Gtk.Align.START)
  if opts.own_line then box:set_margin_top(m.spacing) end
  return box
end

function M.button(text, classes, on_click, opts)
  opts = opts or {}
  local btn = Gtk.Button({ label = text })
  btn:set_halign(opts.halign or Gtk.Align.START)
  btn:set_valign(opts.valign or Gtk.Align.START)
  for _, cls in ipairs(classes or { "sig-action" }) do
    btn:get_style_context():add_class(cls)
  end
  forward_scroll(btn)
  btn.on_clicked = function()
    if is_refreshing() then return end
    if not btn:get_sensitive() then return end
    if on_click then on_click() end
  end
  return btn
end

-- Grouped discrete option controls (pill buttons).
function M.option_group(options, current, on_change, opts)
  opts = opts or {}
  local box = M.button_row()
  local buttons = {}
  for _, opt in ipairs(options) do
    local btn = Gtk.ToggleButton({ label = opt.label })
    btn:get_style_context():add_class("sig-pill")
    btn.on_toggled = function(b)
      if is_refreshing() then return end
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

M.toggle_group = M.option_group

function M.option_row(label_text, options, current, on_change, opts)
  return M.row(label_text, M.option_group(options, current, on_change, opts))
end

M.choice_row = M.option_row

function M.entry(opts)
  opts = opts or {}
  local e = Gtk.Entry()
  e:set_text(tostring(opts.text or ""))
  e:set_placeholder_text(opts.placeholder or "")
  if opts.password then e:set_visibility(false) end
  if opts.hexpand then e:set_hexpand(true) end
  forward_scroll(e)
  if opts.on_changed then e.on_changed = opts.on_changed end
  if opts.on_activate then e.on_activate = opts.on_activate end
  if opts.on_focus_out then e.on_focus_out_event = opts.on_focus_out end
  return e
end

function M.entry_row(parent, label_text, opts)
  opts = opts or {}
  local e = M.entry(opts)
  local r = M.row(label_text, e)
  if parent then parent:pack_start(r, false, false, 0) end
  return e, r
end

-- Toggle switch (GTK drawing area matching Cairo dropdown toggles).
function M.toggle_switch(active, on_change, opts)
  opts = opts or {}
  local theme = state().theme
  local spacing = tonumber(theme.spacing) or 10
  local sw_h, sw_w, default_knob =
    UIKit.toggle_size(tonumber(theme.font_size) or 12, spacing)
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
    local t = state().theme
    local w = area:get_allocated_width()
    local h = area:get_allocated_height()
    local accented = on or hover
    UIKit.set_color(cr, accented and t.accent or t.surface_alt, 1)
    cr:new_path()
    UIKit.rounded_rect(cr, 0, 0, w, h, h / 2)
    cr:fill_preserve()
    cr:set_line_width(1)
    UIKit.set_color(cr, accented and t.accent or t.border, 1)
    cr:stroke()
    local knob_r = math.max(3, h / 2 - math.max(2, math.floor(spacing / 5 + 0.5)))
    local knob_x = on and (w - h / 2) or (h / 2)
    cr:new_path()
    cr:arc(knob_x, h / 2, knob_r, 0, 2 * math.pi)
    UIKit.set_color(cr, on and t.accent_fg or t.muted, 1)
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

function M.toggle_row(label_text, active, on_change, opts)
  return M.row(label_text, M.toggle_switch(active, on_change, opts))
end

function M.stepper(label_text, key, lower, upper, step, opts)
  opts = opts or {}
  step = step or 1
  local raw = state().raw
  local cur = tonumber(raw[key]) or lower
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
    local st = state()
    st.scale_seq = (st.scale_seq or 0) + 1
    local my = st.scale_seq
    GLib.timeout_add(GLib.PRIORITY_DEFAULT, 100, function()
      if not st.window or my ~= st.scale_seq then return false end
      env.change_setting(key, { [key] = text }, { rebuild = opts.rebuild == true })
      local shown_unit = unit ~= "" and unit or (opts.status_unit or "")
      env.set_status(label_text .. ": " .. text ..
        (shown_unit ~= "" and (" " .. shown_unit) or ""))
      return false
    end)
  end

  local function setv(nv)
    if is_refreshing() then return end
    nv = math.max(lower, math.min(upper, math.floor(nv + 0.5)))
    if nv == cur then return end
    cur = nv
    value:set_text(tostring(cur) .. unit)
    schedule_apply(cur)
  end

  minus.on_clicked = function() setv(cur - step) end
  plus.on_clicked = function() setv(cur + step) end

  local st = state()
  st.stepper_widgets = st.stepper_widgets or {}
  st.stepper_widgets[#st.stepper_widgets + 1] = {
    get = function() return cur end,
    step = function(dir) setv(cur + step * (dir or 1)) end,
  }
  return M.row(label_text, box)
end

-- ---------------------------------------------------------------------------
-- Searchable option picker
-- ---------------------------------------------------------------------------

function M.searchable_picker(current_label, options, on_select, opts)
  opts = opts or {}
  local button = Gtk.Button()
  button:get_style_context():add_class("sig-picker")
  button:set_halign(Gtk.Align.START)
  local m = metrics()
  local st = state()
  local font_px = (tonumber(st.theme and st.theme.font_size) or 12) * 96 / 72
  local row_h = math.floor(font_px + 2 * m.button_pad_v + 2 + 0.5)
  local picker_h = opts.height or
    math.floor(row_h * 8 + m.spacing * 7 + 2 * m.window_pad)
  local max_label_w = env.measure_text(current_label or "", false)
  for _, opt in ipairs(options) do
    local w = env.measure_text(opt.label or "", false)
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
      if env.searchable_match(text, hay) then filtered[#filtered + 1] = opt end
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
  if env.register_picker then
    env.register_picker({ button = button, popover = popover, search = search })
  end
  return button
end

function M.setting_row(label_text, options, current_label, on_select, opts)
  opts = opts or {}
  local picker = M.searchable_picker(current_label, options, on_select, {
    placeholder = opts.placeholder or "Search…",
    height = opts.height or 190,
  })
  return M.row(label_text, picker)
end

-- ---------------------------------------------------------------------------
-- Cards and card selectors
-- ---------------------------------------------------------------------------

-- Selectable/clickable card button used by connections, devices, and accounts.
function M.action_card(parent, opts)
  opts = opts or {}
  local m = metrics()
  local btn = Gtk.Button()
  btn:get_style_context():add_class(opts.class or "sig-conn")
  if opts.selected then btn:get_style_context():add_class("sig-selected") end
  btn:set_halign(Gtk.Align.FILL)
  forward_scroll(btn)
  local content = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  local text_box = Gtk.Box({
    orientation = Gtk.Orientation.VERTICAL,
    spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
  })
  text_box:pack_start(label(opts.title or "", opts.title_class or "sig-conn-title"),
    false, false, 0)
  if opts.subtitle and opts.subtitle ~= "" then
    text_box:pack_start(label(opts.subtitle, opts.subtitle_class or "sig-conn-sub"),
      false, false, 0)
  end
  content:pack_start(text_box, true, true, 0)
  if opts.trailing and opts.trailing ~= "" then
    content:pack_end(label(opts.trailing, opts.trailing_class or "sig-conn-active"),
      false, false, 0)
  end
  btn:add(content)
  btn.on_clicked = function()
    if is_refreshing() then return end
    if opts.on_click then defer(opts.on_click) end
  end
  if opts.tooltip then btn:set_tooltip_text(opts.tooltip) end
  if parent then parent:pack_start(btn, false, false, 0) end
  return btn
end

-- Service/startup card with title, subtitle, and a trailing toggle switch.
function M.toggle_card(parent, opts)
  opts = opts or {}
  local m = metrics()
  local block = Gtk.Box({ orientation = Gtk.Orientation.HORIZONTAL, spacing = m.spacing })
  block:get_style_context():add_class(opts.class or "sig-startup")
  block:set_halign(Gtk.Align.FILL)
  local text = Gtk.Box({
    orientation = Gtk.Orientation.VERTICAL,
    spacing = math.max(1, math.floor(m.spacing / 4 + 0.5)),
  })
  text:set_hexpand(true)
  local title = label(opts.title or "", opts.title_class or "sig-startup-title")
  title:set_ellipsize(Pango.EllipsizeMode.END)
  text:pack_start(title, false, false, 0)
  if opts.subtitle and opts.subtitle ~= "" then
    local comment = label(opts.subtitle, opts.subtitle_class or "sig-startup-sub")
    comment:set_ellipsize(Pango.EllipsizeMode.END)
    text:pack_start(comment, false, false, 0)
  end
  block:pack_start(text, true, true, 0)
  block:pack_end(M.toggle_switch(opts.active == true, opts.on_change or function() end),
    false, false, 0)
  if parent then parent:pack_start(block, false, false, 0) end
  return block
end

-- Wallpaper/selector card button (returns the button; caller fills content).
-- Defaults match the wallpaper deck cards; prompt preview tiles can override
-- classes, relief, and focus behavior while reusing the same selector card.
function M.selector_card(opts)
  opts = opts or {}
  local btn = Gtk.Button()
  local sc = btn:get_style_context()
  sc:add_class(opts.class or "wp-card")
  if opts.selected then
    sc:add_class(opts.selected_class or "wp-selected")
  end
  if opts.add then sc:add_class(opts.add_class or "wp-add") end
  if opts.relief then btn:set_relief(opts.relief) end
  if opts.hexpand ~= nil then btn:set_hexpand(opts.hexpand) end
  if opts.width or opts.height then
    btn:set_size_request(opts.width or -1, opts.height or -1)
  end
  btn:set_can_focus(opts.can_focus == true)
  if opts.tooltip then btn:set_tooltip_text(opts.tooltip) end
  forward_scroll(btn)
  if opts.on_click then
    btn.on_clicked = function()
      if is_refreshing() then return end
      opts.on_click()
    end
  end
  return btn
end

-- Conditional group which appears/disappears based on a toggle or another
-- choice. When visible it is a transparent vertical box with standard spacing;
-- when hidden it uses no_show_all so GTK's show_all cannot reveal it.
function M.conditional(parent, visible, builder, opts)
  opts = opts or {}
  local m = metrics()
  local body = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  if not visible then
    body:set_no_show_all(true)
    body:set_visible(false)
  elseif builder then
    builder(body)
  end
  if parent then parent:pack_start(body, false, false, 0) end
  return body
end

M.conditional_group = M.conditional

-- Expandable list/card item: the action card summary always shows, and the
-- selected item builds its detail subsection directly beneath the summary.
function M.accordion_item(parent, opts)
  opts = opts or {}
  local m = metrics()
  local wrap = Gtk.Box({ orientation = Gtk.Orientation.VERTICAL, spacing = m.spacing })
  wrap:set_hexpand(true)
  M.action_card(wrap, opts.card or {})
  if opts.expanded and opts.detail then
    local body = M.subsection(wrap, opts.title or "Details", { flush = true })
    opts.detail(body)
  end
  if parent then parent:pack_start(wrap, false, false, 0) end
  return wrap
end

-- Action-button row with consistent disabled/busy treatment.
function M.action_buttons(items, opts)
  opts = opts or {}
  local box = opts.parent or M.button_row(opts)
  local function add(item)
    local b = M.button(item.label, item.classes, function()
      defer(function() if item.on_click then item.on_click() end end)
    end)
    local busy = opts.busy == true or item.disabled == true
    b:set_sensitive(not busy)
    b:set_opacity(busy and 0.45 or 1)
    box:pack_start(b, false, false, 0)
    return b
  end
  for _, item in ipairs(items or {}) do add(item) end
  return box
end

return M
