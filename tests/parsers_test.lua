-- Regression tests for external command output parsers.
-- Fixtures mirror captured nmcli, bluetoothctl, pactl, wpctl and Niri output.
local H = require("harness")
local Json = require("signal.json")

local tests = {}

local function encode(v) return Json.encode(v) end

-- NetworkManager / nmcli ----------------------------------------------------

tests["nmcli terse parser handles escapes, empty fields and trailing colon"] = function()
  local N = require("signal.network")
  local f = N.parse_terse(" * :My\\:SSID:80:WPA2\\\\x:")
  H.eq(f[1], " * ", "in-use field")
  H.eq(f[2], "My:SSID", "escaped colon")
  H.eq(f[3], "80", "signal")
  H.eq(f[4], "WPA2\\x", "escaped backslash")
  H.eq(f[5], "", "trailing empty field")
end

tests["nmcli status reads radio, device and active SSID"] = function()
  local N = require("signal.network")
  local st = N.parse_status(
    "enabled:enabled\n",
    "wlan0:wifi:connected:HomeNet\neth0:ethernet:unavailable:\n",
    " :OtherNet\n*:Home\\:Net\n")
  H.eq(st.enabled, true, "wifi enabled")
  H.eq(st.hw_enabled, true, "hardware enabled")
  H.eq(st.device, "wlan0", "wifi device")
  H.eq(st.state, "connected", "device state")
  H.eq(st.connection, "HomeNet", "connection name")
  H.eq(st.ssid, "Home:Net", "active SSID with escaped colon")
end

tests["nmcli status tolerates disabled, empty and garbage output"] = function()
  local N = require("signal.network")
  local off = N.parse_status("disabled:enabled\n", "", "")
  H.eq(off.enabled, false, "disabled radio")
  H.eq(off.hw_enabled, true, "hardware switch still enabled")
  local bad = N.parse_status("garbage\n", "not:a:valid\nline\n", "junk\n")
  H.eq(bad.enabled, false, "garbage radio defaults disabled")
  H.eq(bad.device, "", "no wifi device")
end

tests["nmcli saved connections and Wi-Fi listing parse reliably"] = function()
  local N = require("signal.network")
  local saved = N.parse_saved_connections(
    "Home\\:Net:802-11-wireless\nCafe:802-11-wireless\nWired:802-3-ethernet\n")
  H.ok(saved["Home:Net"], "escaped saved name")
  H.ok(saved["Cafe"], "plain saved name")
  H.eq(saved.Wired, nil, "ethernet excluded")
  local st = { ssid = "Home:Net" }
  local list = N.parse_network_listing(
    " :Cafe:42:WPA2:AA\\:BB:CC:DD:EE:FF\n*:Home\\:Net:70:WPA2:11:22:33:44:55:66\n",
    st, saved)
  H.eq(#list, 2, "two deduplicated networks")
  H.eq(list[1].ssid, "Home:Net", "active network sorted first")
  H.eq(list[1].active, true, "active marker")
  H.eq(list[1].saved, true, "saved flag")
  H.eq(list[1].secured, true, "security flag")
  H.eq(list[2].signal, 42, "signal strength")
end

-- BlueZ / bluetoothctl ------------------------------------------------------

local function bt_show(powered, discovering)
  return table.concat({
    "Controller 74:3A:F4:B3:47:54 (public)",
    "\tManufacturer: 0x0002 (2)",
    "\tName: tokyo",
    "\tAlias: tokyo",
    "\tPowered: " .. (powered and "yes" or "no"),
    "\tDiscovering: " .. (discovering and "yes" or "no"),
  }, "\n") .. "\n"
end

tests["bluetooth status parses controller and connected devices"] = function()
  local B = require("signal.bluetooth")
  local st = B.parse_status_outputs(bt_show(true, false),
    "Device 00:E5:C7:04:82:D6 H2\n")
  H.eq(st.available, true)
  H.eq(st.controller, true)
  H.eq(st.address, "74:3A:F4:B3:47:54")
  H.eq(st.powered, true)
  H.eq(st.discovering, false)
  H.eq(st.alias, "tokyo")
  H.eq(st.connected_count, 1)
  H.eq(st.connected_name, "H2")
end

tests["bluetooth status handles powered-off and empty output"] = function()
  local B = require("signal.bluetooth")
  local off = B.parse_status_outputs(bt_show(false, true), "Device 00:E5:C7:04:82:D6 H2\n")
  H.eq(off.powered, false, "powered off")
  H.eq(off.connected_count, 0, "no connected count while powered off")
  local empty = B.parse_status_outputs("", "")
  H.eq(empty.controller, false)
  H.eq(empty.powered, false)
end

tests["bluetooth info and battery parsers tolerate format variants"] = function()
  local B = require("signal.bluetooth")
  local info = B.parse_info_output(table.concat({
    "Device 00:E5:C7:04:82:D6 (public)",
    "\tName: H2",
    "\tAlias: H2",
    "\tIcon: audio-headset",
    "\tPaired: yes",
    "\tBonded: yes",
    "\tTrusted: yes",
    "\tBlocked: no",
    "\tConnected: yes",
    "\tBattery Percentage: 0x5a (90)",
    "\tClass: 0x00240404 (2360324)",
  }, "\n") .. "\n")
  H.eq(info.paired, "yes")
  H.eq(info.connected, "yes")
  H.eq(info.icon, "audio-headset")
  H.eq(B.parse_battery(info), "90%")
  H.eq(B.parse_battery({ ["battery percentage"] = "85" }), "85%")
  H.eq(B.parse_battery({ ["battery percentage"] = "85%" }), "85%")
  H.eq(B.parse_battery({ ["battery percentage"] = "" }), "")
  H.eq(B.parse_battery({}), "")
end

tests["bluetooth filtered lists strip ANSI/CRLF and ignore unrelated lines"] = function()
  local B = require("signal.bluetooth")
  local set = B.parse_filtered_output(
    "\27[0;91mDevice\27[0m AA:BB:CC:DD:EE:FF Old\r\n" ..
    "Device 00:E5:C7:04:82:D6 H2\r\n" ..
    "[DEL] Device 11:22:33:44:55:66 Gone\r\n" ..
    "[CHG] Controller 74:3A:F4:B3:47:54 Discovering: no\r\n")
  H.ok(set["AA:BB:CC:DD:EE:FF"], "ANSI line parsed")
  H.ok(set["00:E5:C7:04:82:D6"], "plain device parsed")
  H.eq(set["11:22:33:44:55:66"], nil, "deleted event line ignored")
  H.eq(set["[CHG]"], nil, "noise ignored")
end

tests["bluetooth error cleaner ignores prompt/event noise and maps errors"] = function()
  local B = require("signal.bluetooth")
  H.eq(B.clean_error(
    "[CHG] Controller 74:3A:F4:B3:47:54 Discovering: no\n" ..
    "Attempting to connect to 00:E5:C7:04:82:D6\n"), "BlueZ request failed")
  H.contains(B.clean_error(
    "Attempting to connect to 00:E5:C7:04:82:D6\n" ..
    "Failed to connect: org.bluez.Error.Failed br-connection-page-timeout\n"),
    "device not reachable", "page timeout")
  H.contains(B.clean_error(
    "Failed to connect: org.bluez.Error.InProgress br-connection-busy\n"),
    "connection already in progress", "busy")
  H.contains(B.clean_error(
    "Failed to connect: org.bluez.Error.Failed br-connection-aborted-by-remote\n"),
    "br-connection-aborted-by-remote", "remote abort preserved")
end

-- PipeWire / WirePlumber / MPRIS -------------------------------------------

tests["wpctl volume parser handles normal, muted and garbage output"] = function()
  local A = require("signal.audio")
  local v, muted = A.parse_volume("Volume: 0.50 [MUTED]\n")
  H.eq(v, 0.5); H.eq(muted, true)
  v, muted = A.parse_volume("Volume: 1.00\n")
  H.eq(v, 1); H.eq(muted, false)
  v, muted = A.parse_volume("garbage\n")
  H.eq(v, 0); H.eq(muted, false)
end

tests["icon SVG sharpening thins strokes and squares caps, joins and corners"] = function()
  local Build = require("signal.icon_theme_build")
  local out = Build.sharpen_svg(
    '<svg><path stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>' ..
    '<rect rx="2" ry="2" stroke="#000" style="stroke-width:2.5;stroke-linecap:round;stroke-linejoin:round"/></svg>')
  H.contains(out, 'stroke-width="2.1"', "stroke-width normalized to common weight")
  H.contains(out, 'stroke-linecap="butt"', "line caps squared")
  H.contains(out, 'stroke-linejoin="miter"', "line joins sharpened")
  H.contains(out, 'rx="0.6"', "rx squared")
  H.contains(out, 'ry="0.6"', "ry squared")
  H.contains(out, "stroke-width:2.62", "inline stroke-width normalized")
  H.contains(out, "stroke-linecap:butt", "inline line cap squared")
  H.contains(out, "stroke-linejoin:miter", "inline line join sharpened")
  H.not_contains(out, 'id="signal-edge"',
    "stroke-based icons are not eroded a second time")
  local filled = Build.sharpen_svg('<svg xmlns="http://www.w3.org/2000/svg">' ..
    '<path fill="#fff" d="M0 0h48v48z"/></svg>')
  H.contains(filled, 'id="signal-edge"',
    "filled geometry erosion filter added")
  H.contains(filled, 'radius="0.24"', "filled geometry erosion radius set")
  H.contains(filled, '<g filter="url(#signal-edge)">',
    "root group wrapped with erosion filter")
  H.eq(Build.add_edge_filter(filled), filled, "edge filter is idempotent")
  H.eq(Build.add_edge_filter('<svg><image href="x"/></svg>'),
    '<svg><image href="x"/></svg>', "raster logos are left untouched")
  H.eq(Build.remove_edge_filter(filled),
    '<svg xmlns="http://www.w3.org/2000/svg">' ..
    '<path fill="#fff" d="M0 0h48v48z"/></svg>', "edge filter removable")
  local nested = '<svg><g><path/></g></svg>'
  H.eq(Build.remove_edge_filter(nested), nested,
    "unfiltered nested groups are preserved")
  local mt = Build.mimetype_svg("application-pdf.svg", "dark")
  H.contains(mt, 'M10 5H29L38 14V43H10Z', "mimetype uses uniform page frame")
  H.contains(mt, 'stroke-width="2.0"', "mimetype uses uniform line weight")
  local place = Build.place_svg("user-home.svg", "dark", 48)
  H.contains(place, 'stroke-width="2.0"', "place icon uses uniform line weight")
  local large = Build.normalize_stroke_widths(
    '<svg viewBox="0 0 1067 1057"><path style="stroke-width:20"/></svg>', 2.1)
  H.contains(large, "stroke-width:46.68", "large viewBox strokes scale to target")
  H.not_contains(large, "stroke-width:20", "large viewBox strokes are not clamped")
  local folder = Build.folder_svg("folder-music.svg", "dark", 48)
  H.contains(folder, 'd="M4 5H18L22 9H44V43H4Z"',
    "folder outline matches file icon height")
  H.contains(folder, 'rx="2.5"', "folder emblem geometry keeps its ellipse shape")
  H.contains(folder, 'transform="translate(24 26) scale(0.64) translate(-24 -27)"',
    "folder emblems are centered and compacted inside the folder body")
  H.contains(folder, 'stroke-width="2.0"', "folder outline keeps uniform line weight")
  local file_icon = Build.mimetype_svg("application-pdf.svg", "dark")
  H.contains(file_icon, '<g transform="translate(24 24)">',
    "file glyphs are centered inside the page body")
  H.contains(file_icon, 'stroke-width="1.5"', "file glyphs use lighter emblem weight")
end

tests["calendar dropdown avoids false missing and unavailable placeholders"] = function()
  local Cal = require("signal.calendar")
  H.eq(Cal.events_placeholder(true, true), "Syncing calendars…",
    "empty events show syncing while background sync runs")
  H.eq(Cal.events_placeholder(false, true), "No upcoming events",
    "connected calendars with no events say no upcoming events")
  H.contains(Cal.events_placeholder(false, false), "No calendars connected",
    "no connected calendars explain what to do")
  H.eq(Cal.mail_status_text({ unread = 2 }, false), "2 unread",
    "cached unread count displays")
  H.eq(Cal.mail_status_text({ unread = nil, error = "Unavailable" }, true),
    "Syncing…", "uncached mail shows syncing while sync runs")
  H.eq(Cal.mail_status_text({ unread = nil, error = "Unavailable" }, false),
    "Unavailable", "mail reports unavailable only after sync")
end

tests["pactl JSON output parser reads sinks and fallback cards"] = function()
  local A = require("signal.audio")
  local sinks = {
    {
      name = "alsa_output.dock",
      description = "Dock Audio",
      state = "SUSPENDED",
      properties = { ["node.name"] = "alsa_output.dock", ["device.id"] = "51" },
    },
    {
      name = "bluez_output.00_E5_C7_04_82_D6.1",
      description = "H2",
      state = "IDLE",
      properties = {
        ["node.name"] = "bluez_output.00_E5_C7_04_82_D6.1",
        ["device.id"] = "83",
      },
    },
  }
  local cards = {
    {
      -- PulseAudio index differs from PipeWire object.id/device.id; matching
      -- must use object.id or every card duplicates its sink in the UI.
      index = 1500, name = "alsa_card.dock",
      properties = { ["object.id"] = "51", ["device.description"] = "Dock" },
      profiles = { ["output:analog-stereo"] = { sinks = 1, priority = 100, available = true, description = "Analog" } },
    },
    {
      index = 1600, name = "bluez_card.unknown",
      properties = { ["object.id"] = "84", ["device.description"] = "Card Only" },
      profiles = {
        off = { sinks = 0, priority = 0, available = true },
        ["headset-head-unit"] = { sinks = 1, priority = 3, available = true, description = "Headset" },
        ["a2dp-sink"] = { sinks = 1, priority = 18, available = true, description = "A2DP" },
      },
    },
  }
  local outputs = A.parse_outputs(encode(sinks), encode(cards),
    "bluez_output.00_E5_C7_04_82_D6.1")
  H.eq(#outputs, 3, "two sinks plus card without an exposed sink")
  H.eq(outputs[1].kind, "sink")
  H.eq(outputs[1].kind == "sink" and outputs[1].state, "SUSPENDED")
  H.eq(outputs[2].default, true, "default sink matched by node name")
  H.eq(outputs[2].state, "IDLE")
  local card = outputs[3]
  H.eq(card.kind, "card")
  H.eq(card.index, 84, "card selection index uses PipeWire object.id")
  H.eq(card.profile, "a2dp-sink", "highest-priority available sink profile")
  H.eq(card.name, "Card Only")
  local empty = A.parse_outputs("not json", "", "")
  H.eq(#empty, 0, "invalid JSON yields no outputs")
end

tests["pactl output parser hides unavailable card ports"] = function()
  local A = require("signal.audio")
  local sinks = {
    { name = "alsa_output.gpu.HiFi__HDMI1__sink",
      description = "Radeon HDMI / DisplayPort 1 Output",
      properties = { ["node.name"] = "alsa_output.gpu.HiFi__HDMI1__sink", ["device.id"] = "49" } },
    { name = "alsa_output.gpu.HiFi__HDMI2__sink",
      description = "Radeon HDMI / DisplayPort 2 Output",
      properties = { ["node.name"] = "alsa_output.gpu.HiFi__HDMI2__sink", ["device.id"] = "49" } },
    { name = "alsa_output.gpu.HiFi__HDMI3__sink",
      description = "Radeon HDMI / DisplayPort 3 Output",
      properties = { ["node.name"] = "alsa_output.gpu.HiFi__HDMI3__sink", ["device.id"] = "49" } },
  }
  local cards = {
    { name = "alsa_card.gpu", properties = { ["object.id"] = "49" },
      ports = {
        ["[Out] HDMI1"] = { description = "HDMI / DisplayPort 1 Output", availability = "available" },
        ["[Out] HDMI2"] = { description = "HDMI / DisplayPort 2 Output", availability = "not available" },
        ["[Out] HDMI3"] = { description = "HDMI / DisplayPort 3 Output", availability = "not available" },
      } },
  }
  local outputs = A.parse_outputs(encode(sinks), encode(cards), "")
  H.eq(#outputs, 1, "only the available HDMI sink is listed")
  H.eq(outputs[1].name, "Radeon HDMI / DisplayPort 1 Output", "connected port kept")
end

tests["pactl output parser scopes unavailable ports to their card"] = function()
  local A = require("signal.audio")
  local sinks = {
    { name = "alsa_output.usb_dac", description = "USB DAC Analog Stereo",
      properties = { ["node.name"] = "alsa_output.usb_dac", ["device.id"] = "90" } },
  }
  local cards = {
    { name = "alsa_card.internal", properties = { ["object.id"] = "49" },
      ports = {
        ["[Out] Analog"] = { description = "Analog Stereo", availability = "not available" },
      } },
    { name = "alsa_card.usb_dac", properties = { ["object.id"] = "90" },
      ports = {
        ["[Out] Analog"] = { description = "Analog Stereo", availability = "available" },
      } },
  }
  local outputs = A.parse_outputs(encode(sinks), encode(cards), "")
  H.eq(#outputs, 1, "a matching description on another card does not hide the sink")
  H.eq(outputs[1].name, "USB DAC Analog Stereo", "unrelated sink kept")
end

tests["playerctl media parser picks playing track and handles malformed rows"] = function()
  local A = require("signal.audio")
  local text = table.concat({
    "Firefox\tfirefox.instance\tPaused\tOld Song\tOld Artist\t\t\t100\t10",
    "Amberol\tamberol\tPlaying\tNew Song\tNew Artist\tAlbum\t\t200\t50",
    "\t\t\t\t\t\t\t\t",
  }, "\n")
  local m = A.media_from_output(text)
  H.eq(m.available, true)
  H.eq(m.status, "Playing")
  H.eq(m.title, "New Song")
  H.eq(m.player, "Amberol")
  H.eq(m.length_us, 200)
  H.eq(m.position_us, 50)
  local none = A.media_from_output("")
  H.eq(none.available, false)
end

-- Niri / display JSON -------------------------------------------------------

tests["Niri display JSON parsing prefers current mode and falls back to logical"] = function()
  local D = require("signal.display")
  local w, h = D.logical_size({ logical = { width = 1920, height = 1080, scale = 1.5 } })
  H.eq(w, 1920); H.eq(h, 1080)
  local pw, ph = D.physical_size({
    current_mode = 1,
    modes = { { width = 1920, height = 1080 }, { width = 3840, height = 2160 } },
  })
  H.eq(pw, 3840); H.eq(ph, 2160)
  pw, ph = D.physical_size({ logical = { width = 2560, height = 1440, scale = 1.25 } })
  H.eq(pw, 3200); H.eq(ph, 1800)
  H.eq(D.stable_name({ make = "Unknown", model = "X", serial = "1", name = "DP-1" }), "DP-1")
  H.eq(D.stable_name({ make = "", model = "", serial = "", name = "DP-1" }), "DP-1",
    "empty EDID (hot-plug race) falls back to the connector name")
  H.eq(D.stable_name({ make = "Dell", model = "U2720Q", serial = "ABC", name = "DP-1" }),
    "Dell U2720Q ABC")
  -- Auto scale keeps the logical resolution near the 3072x1728 target: a
  -- 1920-wide laptop stays at 100%, 4K becomes 125%, 5K becomes 150%.
  H.eq(D.auto_scale(1920, 1200), 1)
  H.eq(D.auto_scale(1920, 1080), 1)
  H.eq(D.auto_scale(2560, 1440), 1)
  H.eq(D.auto_scale(3840, 2160), 1.25)
  H.eq(D.auto_scale(5120, 2880), 1.5)
end

tests["display positions parse fractional logical pixels and render them"] = function()
  local D = require("signal.display")
  -- Scaled outputs can produce fractional logical positions (e.g. 2121.6);
  -- Niri's `position x=… y=…` takes integers only, so these must be rounded
  -- rather than dropped (which left the editor preview and the compositor
  -- disagreeing) or emitted verbatim (which fails Niri validation).
  local x, y = D.parse_position("2121.6,1728")
  H.eq(x, 2122); H.eq(y, 1728)
  x, y = D.parse_position("537.6,1900.8")
  H.eq(x, 538); H.eq(y, 1901)
  x, y = D.parse_position("-1536,100")
  H.eq(x, -1536); H.eq(y, 100)
  x, y = D.parse_position("3072,0")
  H.eq(x, 3072); H.eq(y, 0)
  H.eq(D.parse_position("auto"), nil)
  H.eq(D.parse_position(nil), nil)
  H.eq(D.parse_position(""), nil)
  H.eq(D.parse_position("garbage"), nil)
  -- render_blocks must emit an integer position so Niri accepts the config.
  local saved_outputs = D.outputs
  D.outputs = function()
    return { { name = "DP-7", key = "Big",
      modes = { { width = 3840, height = 2160 } }, current_mode = 0 } }
  end
  local blocks = D.render_blocks({
    display_outputs = '{"Small":{"position":"2121.6,1728"}}', default_scale = "auto",
  })
  D.outputs = saved_outputs
  H.contains(blocks, 'position x=2122 y=1728', "fractional position rendered as integer")
end

tests["arrangement grid snaps to orthogonal cells and rejects diagonals"] = function()
  local D = require("signal.display")
  local big = { x = 0, y = 0, lw = 3072, lh = 1728 }
  -- Small monitor (1536x960) snapped around the big one; the perpendicular axis
  -- is clamped to the neighbour's span, never a free gap or a diagonal.
  local x, y = D.snap_grid(3072, 384, 1536, 960, { big })
  H.eq(x, 3072); H.eq(y, 384) -- right of big, vertical fine-tune kept
  x, y = D.snap_grid(-1000, 384, 1536, 960, { big })
  H.eq(x, -1536); H.eq(y, 384) -- left of big
  x, y = D.snap_grid(768, -800, 1536, 960, { big })
  H.eq(x, 768); H.eq(y, -960) -- above big
  x, y = D.snap_grid(768, 2000, 1536, 960, { big })
  H.eq(x, 768); H.eq(y, 1728) -- below big
  -- Perpendicular is clamped into the neighbour's span when the dragged monitor
  -- overshoots it slightly (still within the adjacent cell).
  x, y = D.snap_grid(3072, 800, 1536, 960, { big })
  H.eq(x, 3072); H.eq(y, 768)
  -- Diagonal cells are rejected (nil).
  local nx, ny = D.snap_grid(3072, -960, 1536, 960, { big })
  H.eq(nx, nil); H.eq(ny, nil)
  nx, ny = D.snap_grid(4608, 1728, 1536, 960, { big })
  H.eq(nx, nil); H.eq(ny, nil)
  -- Outside the 3x3 grid is also rejected.
  nx, ny = D.snap_grid(5000, 0, 1536, 960, { big })
  H.eq(nx, nil); H.eq(ny, nil)
end

tests["display settings follow the connected-monitor profile"] = function()
  local D = require("signal.display")
  local saved = D.outputs
  -- Two monitors connected: profile key is the sorted stable names.
  D.outputs = function()
    return { { name = "eDP-1", key = "eDP-1" }, { name = "DP-7", key = "Samsung" } }
  end
  H.eq(D.profile_key(), "Samsung\teDP-1", "profile key is the sorted monitor set")
  -- Legacy flat map migrates under the current profile.
  local profiles = D.decode_profiles({ display_outputs = '{"eDP-1":{"scale":"1.25"}}' })
  H.ok(profiles["Samsung\teDP-1"] ~= nil, "legacy flat map migrated under current profile")
  H.eq(profiles["Samsung\teDP-1"]["eDP-1"].scale, "1.25", "monitor entry preserved")
  -- decode_settings selects the current profile's map, not another profile's.
  local raw = { display_outputs =
    '{"Samsung\\teDP-1":{"eDP-1":{"scale":"1.25"}},"eDP-1":{"eDP-1":{"scale":"1"}}}' }
  local settings = D.decode_settings(raw)
  H.eq(settings["eDP-1"].scale, "1.25", "current profile's settings selected")
  -- encode_profiles round-trips deterministically.
  local enc = D.encode_profiles({
    ["eDP-1"] = { ["eDP-1"] = { scale = "1" } },
    ["Samsung\teDP-1"] = { ["Samsung"] = { scale = "1.25" }, ["eDP-1"] = { scale = "1.25" } },
  })
  H.contains(enc, "Samsung\\teDP-1", "profile key encoded")
  D.outputs = saved
end

tests["display primary resolves configured, then built-in, then first"] = function()
  local D = require("signal.display")
  local saved_outputs, saved_settings = D.outputs, D.settings_for
  local outputs = {
    { name = "DP-7", key = "Samsung" },
    { name = "eDP-1", key = "eDP-1" },
  }
  D.outputs = function() return outputs end
  D.settings_for = function() return { primary = "off" } end
  H.eq(D.primary_output({}).name, "eDP-1", "no configured primary falls back to built-in")
  D.settings_for = function(out)
    return { primary = (out.key == "Samsung" and "on" or "off") }
  end
  H.eq(D.primary_output({}).name, "DP-7", "configured primary wins over built-in")
  D.outputs = function()
    return { { name = "DP-7", key = "Samsung" }, { name = "DP-8", key = "DP-8" } }
  end
  D.settings_for = function() return { primary = "off" } end
  H.eq(D.primary_output({}).name, "DP-7", "no built-in falls back to first output")
  D.outputs, D.settings_for = saved_outputs, saved_settings
end

tests["display output signature sorts stable names with |"] = function()
  local D = require("signal.display")
  local list = {
    { name = "eDP-1" },
    { name = "DP-7", make = "Samsung", model = "LU28R55", serial = "HCP" },
  }
  H.eq(D.output_signature(list), "Samsung LU28R55 HCP|eDP-1",
    "signature is sorted stable names joined by |")
  H.eq(D.output_signature({ { name = "eDP-1" } }), "eDP-1",
    "single output signature is its stable name")
  H.eq(D.output_signature({}), "", "empty set has an empty signature")
end

tests["greeter output blocks omit position but keep scale and primary"] = function()
  local D = require("signal.display")
  local saved = D.outputs
  D.outputs = function()
    return { { name = "eDP-1", key = "eDP-1" } }
  end
  local raw = {
    default_scale = "auto",
    display_outputs = '{"eDP-1":{"eDP-1":{"position":"3072,386","primary":"on","scale":"1.25"}}}',
  }
  local blocks = D.render_blocks(raw)
  H.contains(blocks, "position x=3072 y=386", "session blocks keep the arrangement")
  local greeter = D.render_greeter_blocks(raw)
  H.not_contains(greeter, "position", "greeter blocks omit the spatial arrangement")
  H.contains(greeter, "focus-at-startup", "greeter blocks still mark the primary")
  H.contains(greeter, "scale 1.25", "greeter blocks keep the scale")
  D.outputs = saved
end

tests["display-watch reconciles a stale render at startup"] = function()
  local W = require("cli.display_watch")
  -- Stale render (dual monitor) vs live single monitor: reconcile after settle.
  local s = { last = nil, pending = nil, stable = 0 }
  H.ok(not W.step(s, "eDP-1", "Samsung|eDP-1", 1), "first poll arms the reconcile")
  H.ok(W.step(s, "eDP-1", "Samsung|eDP-1", 1), "second stable poll fires reload")
  -- Matching render: nothing to do.
  s = { last = nil, pending = nil, stable = 0 }
  H.ok(not W.step(s, "eDP-1", "eDP-1", 1), "matching render arms nothing")
  H.ok(not W.step(s, "eDP-1", "eDP-1", 1), "no reload when render matches live")
  -- Missing signature (pre-sidecar version): reconcile to backfill it.
  s = { last = nil, pending = nil, stable = 0 }
  H.ok(not W.step(s, "eDP-1", nil, 1), "missing signature arms reconcile")
  H.ok(W.step(s, "eDP-1", nil, 1), "missing signature reloads")
  -- Hot-plug change is still detected after a matching startup.
  s = { last = nil, pending = nil, stable = 0 }
  H.ok(not W.step(s, "eDP-1", "eDP-1", 1), "startup: matching")
  H.ok(not W.step(s, "eDP-1", "eDP-1", 1), "startup: still matching")
  H.ok(not W.step(s, "Samsung|eDP-1", "eDP-1", 1), "change detected, not yet stable")
  H.ok(W.step(s, "Samsung|eDP-1", "eDP-1", 1), "stable change reloads")
end

-- Waybar JSON contract ------------------------------------------------------

tests["waybar Bluetooth payload covers states and multiple devices"] = function()
  local WB = require("cli.waybar_bluetooth")
  H.eq(WB.payload({ available = false }).class, "no-controller")
  H.eq(WB.payload({ available = true, controller = true, powered = false }).class, "off")
  local on = WB.payload({ available = true, controller = true, powered = true,
    connected_count = 0 })
  H.eq(on.class, "on"); H.eq(on.text, "")
  local one = WB.payload({ available = true, controller = true, powered = true,
    connected_count = 1, connected_name = "H2" })
  H.eq(one.class, "connected")
  H.eq(one.text, "\u{2002}H2")
  H.eq(one.tooltip, "Bluetooth · H2")
  local two = WB.payload({ available = true, controller = true, powered = true,
    connected_count = 2, connected_name = "H2" }, {
      { name = "H2", address = "00:E5:C7:04:82:D6", connected = true, battery = "90%" },
      { name = "Speaker", address = "11:22:33:44:55:66", connected = true },
      { name = "Off", address = "AA:BB:CC:DD:EE:FF", connected = false },
    })
  H.eq(two.text, "\u{2002}2 Devices")
  H.contains(two.tooltip, "Bluetooth · 2 connected")
  H.contains(two.tooltip, "H2 · 90%")
  H.contains(two.tooltip, "Speaker")
  H.not_contains(two.tooltip, "Off")
  local escaped = WB.payload({ available = true, controller = true, powered = true,
    connected_count = 1, connected_name = "A&B" })
  H.eq(escaped.text, "\u{2002}A&amp;B")
end

-- Manuscript theme ---------------------------------------------------------

tests["Manuscript theme derives roles and renders palette templates"] = function()
  local MT = require("signal.manuscript_theme")
  local U = require("signal.util")
  local S = require("signal")
  local function palette(dark)
    local p = dark and {
      bg = "#161210", surface = "#251d1b", surface_alt = "#362a26",
      fg = "#e8e4e3", muted = "#b2a49f", border = "#584741",
      accent = "#f05a56", accent_fg = "#161313", urgent = "#df6966",
    } or {
      bg = "#f5f3f2", surface = "#fbfbfb", surface_alt = "#e9e6e5",
      fg = "#211d1c", muted = "#716866", border = "#c9c2c0",
      accent = "#d81813", accent_fg = "#fafafa", urgent = "#c02d29",
    }
    for i = 0, 15 do p["ansi" .. i] = string.format("#%02x%02x%02x", i * 12, 80 + i, 160) end
    return p
  end
  local light, dark = palette(false), palette(true)
  local roles = MT.roles(dark)
  for _, key in ipairs(MT.ROLE_KEYS) do
    H.ok(tostring(roles[key]):match("^#%x%x%x%x%x%x$") ~= nil,
      "valid role color for " .. key)
  end
  local Auto = require("signal.autotheme")
  H.ok(Auto.contrast(roles.h1, roles.bg) >= 4.5, "heading contrast on background")
  H.eq(roles.inline_code_bg, dark.surface_alt, "inline code uses surface")
  H.eq(roles.code_bg, dark.surface_alt, "code block uses surface")
  H.ok(Auto.contrast(roles.ansi1, roles.bg) >= 4.5, "syntax keyword contrast")
  local t = { appearance = "dark", corner_radius = 5, spacing = 10, padding = 10 }
  local vars, lr, dr = MT.vars(t, light, dark)
  local conf_tmpl = assert(U.read(S.ROOT .. "/config/manuscript/theme.conf.tmpl"))
  local conf = U.render(conf_tmpl, vars)
  H.contains(conf, "mode=dark", "mode recorded")
  H.contains(conf, "dark_h1=" .. dr.h1, "dark heading color rendered")
  H.contains(conf, "light_bg=" .. light.bg, "light background rendered")
  H.not_contains(conf, "{{", "no unresolved palette placeholders")

  local sv_tmpl = assert(U.read(S.ROOT .. "/config/manuscript/gtksourceview.xml.tmpl"))
  local sv_vars = { id = "signal-dark", name = "Signal Dark" }
  for k, v in pairs(dr) do sv_vars[k] = v end
  local sv = U.render(sv_tmpl, sv_vars)
  H.contains(sv, 'id="signal-dark"', "scheme id")
  H.contains(sv, 'foreground="' .. dark.fg .. '"', "scheme foreground")
  H.not_contains(sv, "{{", "no unresolved scheme placeholders")

  local patch = assert(U.read(S.ROOT .. "/patches/manuscript-1.8.0-signal-theme.patch"))
  H.contains(patch, 'find_syntax_by_name("PHP Source")',
    "PHP fences start in PHP mode without requiring <?php")
  H.contains(patch, 'add("entity.name.type, support.type"',
    "storage.type stays a type scope instead of overriding keywords")
  H.contains(patch, "mode_is_dark", "generated mode is authoritative")
  H.contains(patch, "adw::ColorScheme::ForceLight", "light mode forces libadwaita light live")
  H.contains(patch, "adw::ColorScheme::ForceDark", "dark mode forces libadwaita dark live")
  H.contains(patch, "monitor_directory", "theme watcher survives atomic replacement")
  H.contains(patch, "sync_theme_from_file", "theme changes refresh palette, scheme and CSS")
  H.contains(patch, "refresh_theme_tags", "ephemeral search/status tags refresh on theme change")
  H.contains(patch, "signal_theme::active(is_dark).tag().hash(&mut h)",
    "render cache includes the palette tag")
end

-- Battery sysfs + Waybar payload -------------------------------------------

tests["battery sysfs parsing and Waybar payload handle charging and desktops"] = function()
  local U = require("signal.util")
  local B = require("signal.battery")
  local WB = require("cli.waybar_battery")
  local p = io.popen("mktemp -d " .. U.shell_quote((os.getenv("TMPDIR") or "/tmp") ..
    "/signal-battery-test-XXXXXX") .. " 2>/dev/null")
  local root = p and p:read("*l") or nil
  if p then p:close() end
  assert(root and root ~= "", "could not create battery fixture dir")
  local function write(rel, value)
    local path = root .. "/" .. rel
    local dir = path:match("^(.*)/[^/]+$")
    U.mkdir(dir)
    assert(U.write(path, tostring(value) .. "\n"))
  end
  local ok_call, err = pcall(function()
    write("BAT0/type", "Battery")
    write("BAT0/model_name", "Laptop Pack")
    write("BAT0/capacity", "40")
    write("BAT0/status", "Charging")
    write("BAT0/energy_now", "20000000")
    write("BAT0/energy_full", "50000000")
    write("BAT0/power_now", "20000000")
    local list = B.batteries(root)
    H.eq(#list, 1, "one battery detected")
    local b = list[1]
    H.eq(b.capacity, 40, "capacity")
    H.eq(b.charging, true, "charging flag")
    H.eq(b.display_name, "Laptop Pack", "model name")
    H.eq(math.floor(b.eta_seconds + 0.5), 5400, "time to full estimate")
    local summary = B.summary(list)
    local payload = WB.payload(summary, -100)
    H.eq(payload.class, "charging", "charging CSS class")
    H.contains(payload.text, WB.GLYPHS.charging, "lightning icon while charging")
    H.contains(payload.text, "40%", "percent in bar text")
    H.contains(payload.text, 'rise="-100"', "icon vertical rise")
    H.contains(payload.tooltip, "Charging", "charging tooltip")
    H.contains(payload.tooltip, "1 h 30 min until full", "time-to-full tooltip")

    -- At 100% while plugged in the kernel reports "Full": still a lightning
    -- bolt (not the full-battery icon), and the percent remains visible.
    write("BAT0/capacity", "100")
    write("BAT0/status", "Full")
    local full_summary = B.summary(B.batteries(root))
    H.eq(full_summary.plugged, true, "full battery is plugged in")
    local full_payload = WB.payload(full_summary, -100)
    H.contains(full_payload.text, WB.GLYPHS.charging, "lightning icon at 100% while plugged")
    H.contains(full_payload.text, "100%", "percent still shown at full")

    -- "Not charging" while plugged (at a charge limit) reports as Full, with
    -- the battery health when it has worn below design capacity.
    write("BAT0/capacity", "98")
    write("BAT0/status", "Not charging")
    write("BAT0/energy_full_design", "57000000")
    local worn_summary = B.summary(B.batteries(root))
    H.eq(worn_summary.charged, true, "not-charging battery is charged")
    H.eq(worn_summary.health, 88, "health = current full / design full")
    local worn_payload = WB.payload(worn_summary, -100)
    H.contains(worn_payload.tooltip, "Full", "not charging shows Full")
    H.contains(worn_payload.tooltip, "88% health", "worn battery reports health")

    -- Restore the charging state for the dual-battery assertions below.
    write("BAT0/capacity", "40")
    write("BAT0/status", "Charging")

    write("BAT1/type", "Battery")
    write("BAT1/model_name", "Slice")
    write("BAT1/charge_now", "2500000")
    write("BAT1/charge_full", "5000000")
    write("BAT1/current_now", "1000000")
    write("BAT1/status", "Discharging")
    local both = B.batteries(root)
    H.eq(#both, 2, "both batteries detected")
    local dual = B.summary(both)
    H.eq(dual.capacity, 45, "weighted aggregate capacity")
    local dual_payload = WB.payload(dual, -80)
    H.contains(dual_payload.tooltip, "Laptop Pack", "per-battery tooltip line")
    H.contains(dual_payload.tooltip, "Slice", "second battery tooltip line")
    H.contains(dual_payload.tooltip, "2 h 30 min remaining",
      "discharging estimate in tooltip")

    local empty_root = root .. "/empty"
    U.mkdir(empty_root)
    H.eq(#B.batteries(empty_root), 0, "desktop has no batteries")
    local empty_payload = WB.payload(B.summary(B.batteries(empty_root)), -100)
    H.eq(empty_payload.text, "", "desktop payload is empty")
    H.eq(empty_payload.class, "none", "desktop payload class")
  end)
  U.run("rm -rf " .. U.shell_quote(root), { log = "/dev/null" })
  if not ok_call then error(err, 0) end
end

-- Version from git ---------------------------------------------------------

tests["JSON decoder handles strings, escapes, unicode, numbers and errors"] = function()
  local value, err = Json.decode([[{
    "string": "plain \"quoted\" \\ slash \/ newline\n tab\t",
    "unicode": "\u00e9\uD83D\uDE00",
    "numbers": [-12, 3.5, 1e+3, -2.5E-2, 0],
    "flags": [true, false, null],
    "empty_obj": {},
    "empty_arr": []
  }]])
  H.ok(value ~= nil, "valid JSON decodes: " .. tostring(err))
  H.eq(value.string, 'plain "quoted" \\ slash / newline\n tab\t', "escaped string")
  H.eq(value.unicode, "é😀", "unicode escapes and surrogate pairs")
  H.eq(value.numbers[1], -12, "negative integer")
  H.eq(value.numbers[2], 3.5, "decimal")
  H.eq(value.numbers[3], 1000, "positive exponent")
  H.eq(value.numbers[5], 0, "zero")
  H.ok(math.abs(value.numbers[4] + 0.025) < 1e-12, "negative exponent")
  H.eq(value.flags[1], true, "true")
  H.eq(value.flags[2], false, "false")
  H.eq(value.flags[3], nil, "null becomes nil")
  H.eq(next(value.empty_obj), nil, "empty object")
  H.eq(#value.empty_arr, 0, "empty array")
  local bad, bad_err = Json.decode('{"a":}')
  H.ok(bad == nil and bad_err ~= nil, "invalid JSON returns an error")
  local trailing = Json.decode("{} trailing")
  H.ok(trailing == nil, "trailing data is rejected")
end

tests["version uses the latest version tag plus commits since then"] = function()
  local V = require("signal.version")
  H.eq(V.version_tag("v0.1.0"), "0.1.0")
  H.eq(V.version_tag("0.2.3"), "0.2.3")
  H.eq(V.version_tag("release"), nil)

  H.eq(V.detect("/unused", function(args)
    if args:find("^tag ") then return "" end
    return nil
  end), "0.1.0", "untagged base version")

  H.eq(V.detect("/unused", function(args)
    if args:find("^tag ") then return "v0.2.0\nv0.1.0\n" end
    H.contains(args, "rev-list --count 'v0.2.0'..HEAD",
      "commits since latest version tag")
    return "4\n"
  end), "0.2.4", "latest tag plus commits in patch number")

  H.eq(V.detect("/unused", function(args)
    if args:find("^tag ") then return "v0.2.3\n" end
    return "4\n"
  end), "0.2.7", "existing patch tag plus commits")

  H.eq(V.detect("/unused", function(args)
    if args:find("^tag ") then return "v0.2.0\n" end
    return "0\n"
  end), "0.2.0", "exact version tag")

  local S = require("signal")
  H.eq(S.VERSION, V.detect(S.ROOT), "runtime version matches git detection")
end

tests["notification actions parser keeps explicit actions and drops the default"] = function()
  local NA = require("signal.notification_actions")
  -- mako lists actions in reverse order (see M.parse), so the fixture does too.
  local sample = table.concat({
    "Notification 13: Hello",
    "  App name: testapp",
    "  Urgency: normal",
    "Notification 12: Test title",
    "  App name: testapp",
    "  Urgency: normal",
    "  Actions:",
    "    open: Open mail",
    "    reply: Reply",
    "    default: Open",
  }, "\n")
  local actions = NA.non_default_actions(sample, 12)
  H.eq(#actions, 2, "default action is excluded, explicit actions kept")
  H.eq(actions[1].key, "reply"); H.eq(actions[1].title, "Reply")
  H.eq(actions[2].key, "open"); H.eq(actions[2].title, "Open mail")
  H.eq(#NA.non_default_actions(sample, 13), 0, "notification without actions has none")
  H.eq(#NA.non_default_actions("Notification 5: X\n  Actions:\n    default: Open\n", 5), 0,
    "a default-only notification has no menu actions")
end

tests["notification action menu always ends with Dismiss"] = function()
  local NA = require("signal.notification_actions")
  local items = NA.menu_items({ { key = "reply", title = "Reply" } })
  H.eq(#items, 2, "one explicit action plus Dismiss")
  H.eq(items[1].key, "reply"); H.eq(items[1].title, "Reply")
  H.eq(items[1].glyph, "\u{e15e}", "Reply maps to the reply icon")
  H.eq(items[2].dismiss, true); H.eq(items[2].title, "Dismiss")
  H.eq(items[2].glyph, "\u{e5cd}", "Dismiss maps to the close icon")
  local only_dismiss = NA.menu_items({})
  H.eq(#only_dismiss, 1, "no explicit actions still offers Dismiss")
  H.eq(only_dismiss[1].dismiss, true)
end

tests["notification titled default action leads the menu"] = function()
  local NA = require("signal.notification_actions")
  local sample = table.concat({
    "Notification 9: Hi",
    "  App name: testapp",
    "  Actions:",
    "    reply: Reply",
    "    default: Open wallpaper",
  }, "\n")
  local info = NA.parse(sample, 9)
  H.eq(info.default_action.key, "default", "titled default is captured")
  H.eq(info.default_action.title, "Open wallpaper")
  H.eq(#info.actions, 1, "explicit actions stay separate")
  local items = NA.menu_items(info.actions, info.default_action)
  H.eq(#items, 3, "default + explicit + dismiss")
  H.eq(items[1].key, "default", "default comes first")
  H.eq(items[1].title, "Open wallpaper")
  H.eq(items[2].key, "reply", "explicit actions follow")
  H.eq(items[3].dismiss, true, "dismiss is last")
end

tests["notification title-less default is left-click only"] = function()
  local NA = require("signal.notification_actions")
  local info = NA.parse("Notification 9: Hi\n  Actions:\n    default: \n", 9)
  H.eq(info.default_action, nil, "empty-title default is dropped")
  local items = NA.menu_items(info.actions, info.default_action)
  H.eq(#items, 1, "only Dismiss remains")
  H.eq(items[1].dismiss, true)
end

tests["notification action icons match titles with a fallback"] = function()
  local NA = require("signal.notification_actions")
  H.eq(NA.action_glyph("Reply"), "\u{e15e}", "reply icon")
  H.eq(NA.action_glyph("Reply All"), "\u{e15f}", "reply all icon")
  H.eq(NA.action_glyph("Open"), "\u{e89e}", "open icon")
  H.eq(NA.action_glyph("Mark as read"), "\u{f18c}", "mark as read icon")
  H.eq(NA.action_glyph("Delete forever"), "\u{e92b}", "delete forever icon")
  H.eq(NA.action_glyph("Archive"), "\u{e149}", "archive icon")
  H.eq(NA.action_glyph("Call back"), "\u{e0b0}", "call icon")
  H.eq(NA.action_glyph("Something unusual"), "\u{e8b8}", "unknown action falls back")
end

tests["notification body parses from busctl JSON"] = function()
  local NA = require("signal.notification_actions")
  local sample = '{"type":"aa{sv}","data":[['
    .. '{"app-name":{"type":"s","data":"Telegram"},'
    .. '"summary":{"type":"s","data":"New message"},'
    .. '"body":{"type":"s","data":"Hello there"},'
    .. '"id":{"type":"u","data":42},'
    .. '"actions":{"type":"a{ss}","data":{"reply":"Reply"}}}]]}'
  H.eq(NA.parse_busctl_body(sample, 42), "Hello there", "body is found by id")
  H.eq(NA.parse_busctl_body(sample, 99), nil, "missing id returns nil")
end

return tests
