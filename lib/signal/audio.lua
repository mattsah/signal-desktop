-- PipeWire/WirePlumber + MPRIS helpers for the Waybar media/volume dropdown.
local S = require("signal")
local U = require("signal.util")

local M = {}

local trim = U.trim

local Json = require("signal.json")

local function read_pipe(p)
  if not p then return "" end
  local out = p:read("*a") or ""
  p:close()
  return out
end

local function read_cmd(cmd)
  return read_pipe(io.popen(cmd, "r"))
end

local function run(cmd)
  local ok, _, out = U.run(cmd, { log = "/dev/null" })
  return ok, out or ""
end

local function parse_volume(out)
  local vol = tonumber((out or ""):match("Volume:%s*([%d%.]+)")) or 0
  local muted = (out or ""):find("%[MUTED%]") ~= nil
  return vol, muted
end

local function decode_json(text)
  if not text or text == "" then return {} end
  local ok, data = pcall(Json.decode, text)
  if ok and type(data) == "table" then return data end
  return {}
end

local function parse_outputs(sinks_json, cards_json, default)
  -- Card ports marked "not available" (e.g. unconnected HDMI/DisplayPort)
  -- correspond to sinks that should be hidden rather than listed. Scope each
  -- card's unavailable ports by object.id (matching a sink's device.id) so a
  -- description collision on another card can't hide an unrelated sink.
  local unavailable_by_card = {}
  for _, c in ipairs(decode_json(cards_json)) do
    if type(c) == "table" and type(c.ports) == "table" then
      local props = type(c.properties) == "table" and c.properties or {}
      local card_id = props["object.id"]
      if card_id == nil then card_id = c.index end
      card_id = tostring(card_id or "")
      local set = {}
      for _, p in pairs(c.ports) do
        if type(p) == "table" and p.availability == "not available"
          and type(p.description) == "string" and p.description ~= "" then
          set[p.description] = true
        end
      end
      if card_id ~= "" and next(set) then unavailable_by_card[card_id] = set end
    end
  end
  local function hidden(desc, dev_id)
    if type(desc) ~= "string" or desc == "" then return false end
    local set = dev_id and dev_id ~= "" and unavailable_by_card[dev_id] or nil
    if not set then return false end
    for d in pairs(set) do
      if desc:find(d, 1, true) then return true end
    end
    return false
  end

  local outputs = {}
  local seen = {}
  for _, s in ipairs(decode_json(sinks_json)) do
    if type(s) == "table" and type(s.name) == "string" and s.name ~= "" then
      local props = type(s.properties) == "table" and s.properties or {}
      local node = props["node.name"]
      if type(node) ~= "string" or node == "" then node = s.name end
      local desc = s.description
      if type(desc) ~= "string" or desc == "" then desc = props["device.description"] end
      if type(desc) ~= "string" or desc == "" then desc = s.name end
      local dev_id = props["device.id"]
      dev_id = dev_id ~= nil and tostring(dev_id) or ""
      if not hidden(desc, dev_id) then
        outputs[#outputs + 1] = {
          kind = "sink",
          sink_name = node,
          name = desc,
          description = desc,
          device_id = dev_id,
          state = s.state,
          default = (node == default or s.name == default),
        }
        if dev_id ~= "" then seen[dev_id] = true end
      end
    end
  end
  for _, c in ipairs(decode_json(cards_json)) do
    if type(c) == "table" and type(c.name) == "string" then
      local props = type(c.properties) == "table" and c.properties or {}
      -- pactl's card "index" is the PulseAudio module index, while sink
      -- "device.id" is the PipeWire object id. The card's object.id matches
      -- the sink's device.id, so use it to detect cards with a live sink and
      -- to select the right card in M.select_output.
      local card_id = props["object.id"]
      if card_id == nil then card_id = c.index end
      local idx = tostring(card_id or "")
      local best_key, best_pri, best_desc = nil, -math.huge, nil
      local profiles = type(c.profiles) == "table" and c.profiles or {}
      for key, p in pairs(profiles) do
        if type(key) == "string" and key ~= "pro-audio" and key ~= "off" and
           type(p) == "table" and (tonumber(p.sinks) or 0) > 0 and p.available == true then
          local pri = tonumber(p.priority) or 0
          if not best_key or pri > best_pri then
            best_key, best_pri, best_desc = key, pri, p.description
          end
        end
      end
      if best_key and best_desc and idx ~= "" and not seen[idx] then
        local desc = props["device.description"]
        if type(desc) ~= "string" or desc == "" then desc = c.name end
        outputs[#outputs + 1] = {
          kind = "card",
          index = tonumber(card_id),
          card = c.name,
          profile = best_key,
          name = desc,
          description = best_desc,
          default = false,
        }
      end
    end
  end
  return outputs
end

-- Exposed for parser regression tests against captured wpctl/pactl output.
M.parse_volume = parse_volume
M.parse_outputs = parse_outputs

function M.volume()
  return parse_volume(read_cmd("LC_ALL=C wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null"))
end

local function read_outputs()
  local p_default = io.popen("LC_ALL=C pactl get-default-sink 2>/dev/null", "r")
  local p_sinks = io.popen("LC_ALL=C pactl -f json list sinks 2>/dev/null", "r")
  local p_cards = io.popen("LC_ALL=C pactl -f json list cards 2>/dev/null", "r")
  local default = trim(read_pipe(p_default))
  local sinks_json = read_pipe(p_sinks)
  local cards_json = read_pipe(p_cards)
  return parse_outputs(sinks_json, cards_json, default)
end

function M.sinks()
  -- Kept for callers that only need active sinks.
  local p_default = io.popen("LC_ALL=C pactl get-default-sink 2>/dev/null", "r")
  local p_sinks = io.popen("LC_ALL=C pactl -f json list sinks 2>/dev/null", "r")
  local default = trim(read_pipe(p_default))
  local sinks_json = read_pipe(p_sinks)
  local out = {}
  for _, item in ipairs(parse_outputs(sinks_json, "", default)) do
    if item.kind == "sink" then out[#out + 1] = item end
  end
  return out
end

function M.outputs()
  return read_outputs()
end

-- Fetch volume, outputs and (optionally) MPRIS media state in parallel so the
-- dropdown opens in one backend round-trip instead of five sequential shells.
-- Begin returns live pipe handles so the CLI can start them before GTK loads.
function M.snapshot_begin(with_media)
  local handles = {
    volume = io.popen("LC_ALL=C wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null", "r"),
    default = io.popen("LC_ALL=C pactl get-default-sink 2>/dev/null", "r"),
    sinks = io.popen("LC_ALL=C pactl -f json list sinks 2>/dev/null", "r"),
    cards = io.popen("LC_ALL=C pactl -f json list cards 2>/dev/null", "r"),
  }
  if with_media then
    handles.media = io.popen("LC_ALL=C playerctl -a metadata --format " ..
      U.shell_quote(M.MEDIA_FORMAT or "{{playerName}}\t{{playerInstance}}\t{{status}}\t{{title}}\t{{artist}}\t{{album}}\t{{mpris:artUrl}}\t{{mpris:length}}\t{{position}}") ..
      " 2>/dev/null", "r")
  end
  return { handles = handles, with_media = with_media == true }
end

function M.snapshot_close(prefetch)
  if not prefetch or not prefetch.handles then return end
  for _, p in pairs(prefetch.handles) do
    if p then p:close() end
  end
  prefetch.handles = {}
end

function M.snapshot_finish(prefetch)
  local handles = prefetch and prefetch.handles or {}
  if prefetch then prefetch.handles = {} end
  local data = {}
  for key, p in pairs(handles) do data[key] = read_pipe(p) end
  local volume, muted = parse_volume(data.volume)
  local default = trim(data.default or "")
  local outputs = parse_outputs(data.sinks or "", data.cards or "", default)
  local media = (prefetch and prefetch.with_media) and
    M.media_from_output(data.media or "") or nil
  return { volume = volume, muted = muted, outputs = outputs, media = media }
end

function M.snapshot(with_media)
  return M.snapshot_finish(M.snapshot_begin(with_media))
end

local function move_streams(sink_name)
  local ok, out = run("pactl list short sink-inputs 2>/dev/null")
  if not ok then return end
  for line in (out .. "\n"):gmatch("(.-)\n") do
    local id = line:match("^(%d+)")
    if id then
      run("pactl move-sink-input " .. id .. " " .. U.shell_quote(sink_name) .. " 2>/dev/null")
    end
  end
end

function M.select_output(item)
  if not item then return false, "no output selected" end
  if item.kind == "sink" and item.sink_name then
    local ok, err = run("pactl set-default-sink " ..
      U.shell_quote(item.sink_name) .. " 2>/dev/null")
    if ok then move_streams(item.sink_name) end
    return ok, err
  elseif item.kind == "card" and item.card and item.profile then
    -- Avoid cycling the card off when it is already on the requested profile;
    -- tearing down a Bluetooth transport just to recreate it can leave the
    -- headset and BlueZ in a bad state. Bluetooth profile switches can also
    -- take a few seconds to expose their sink node.
    local ok, err = run("pactl set-card-profile " .. U.shell_quote(item.card) ..
      " " .. U.shell_quote(item.profile) .. " 2>/dev/null")
    if not ok then return false, err or "profile switch failed" end
    local idx = tostring(item.index or "")
    for _ = 1, 80 do
      os.execute("sleep 0.05")
      for _, s in ipairs(M.sinks()) do
        if s.device_id == idx then
          local ok2 = run("pactl set-default-sink " ..
            U.shell_quote(s.sink_name) .. " 2>/dev/null")
          if ok2 then move_streams(s.sink_name) end
          return ok2
        end
      end
    end
    return false, "output device did not appear"
  end
  return false, "invalid output selection"
end

function M.set_default(name)
  return M.select_output({ kind = "sink", sink_name = name })
end

function M.set_volume(v)
  v = math.max(0, math.min(1, tonumber(v) or 0))
  return run(string.format("wpctl set-volume @DEFAULT_AUDIO_SINK@ %.3f 2>/dev/null", v))
end

function M.toggle_mute()
  return run("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle 2>/dev/null")
end

function M.mute_mic()
  return run("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle 2>/dev/null")
end

local PRIME_WAV = S.CACHE .. "/bluetooth-prime.wav"

local function ensure_prime_wav()
  if U.exists(PRIME_WAV) then return PRIME_WAV end
  U.mkdir(S.CACHE)
  local rate, channels, bits = 48000, 2, 16
  local bytes_per_sample = 2
  local frames = math.floor(rate * 0.20)
  local data_size = frames * channels * bytes_per_sample
  local byte_rate = rate * channels * bytes_per_sample
  local block_align = channels * bytes_per_sample
  local f = io.open(PRIME_WAV, "wb")
  if not f then return nil end
  f:write("RIFF", string.pack("<I4", 36 + data_size), "WAVEfmt ",
    string.pack("<I4", 16),
    string.pack("<I2I2I4I4I2I2", 1, channels, rate, byte_rate, block_align, bits),
    "data", string.pack("<I4", data_size), string.rep("\0", data_size))
  f:close()
  return PRIME_WAV
end

-- Start a Bluetooth A2DP transport with a short silent stream. Some headsets
-- drop the link if no media stream starts soon after connecting, and with
-- WirePlumber's suspend timeout disabled the primed sink then stays running.
function M.prime_sink(sink_name)
  if not sink_name or not tostring(sink_name):match("^bluez_output%.") then return false end
  local wav = ensure_prime_wav()
  if not wav then return false end
  local cmd
  local pw = U.which("pw-play")
  if pw then
    cmd = U.shell_quote(pw) .. " --volume=0 " ..
      U.shell_quote("--target=" .. sink_name) .. " " .. U.shell_quote(wav)
  else
    local pa = U.which("paplay")
    if not pa then return false end
    cmd = U.shell_quote(pa) .. " --volume=0 --device=" ..
      U.shell_quote(sink_name) .. " " .. U.shell_quote(wav)
  end
  os.execute("timeout 3 " .. cmd .. " >/dev/null 2>&1 &")
  return true
end

-- Make the connected Bluetooth headset the selected, ready audio output:
-- repair a missing A2DP sink if needed, switch default + active streams, and
-- prime an idle/suspended transport so the headset stays connected.
function M.ensure_bluetooth_audio(addr, opts)
  opts = opts or {}
  local function find_sink()
    for _, s in ipairs(M.sinks()) do
      if s.sink_name and s.sink_name:match("^bluez_output%.") then
        if not addr then return s end
        local prefix = "bluez_output." ..
          tostring(addr):upper():gsub(":", "_") .. "."
        if s.sink_name:sub(1, #prefix) == prefix then return s end
      end
    end
    return nil
  end
  local sink = find_sink()
  if not sink and addr then
    local card = "bluez_card." .. tostring(addr):upper():gsub(":", "_")
    run("pactl set-card-profile " .. U.shell_quote(card) ..
      " a2dp-sink 2>/dev/null")
    for _ = 1, 30 do
      os.execute("sleep 0.1")
      sink = find_sink()
      if sink then break end
    end
  end
  if not sink then return false end
  local current = trim(read_cmd("LC_ALL=C pactl get-default-sink 2>/dev/null"))
  if current ~= sink.sink_name then
    run("pactl set-default-sink " .. U.shell_quote(sink.sink_name) .. " 2>/dev/null")
    move_streams(sink.sink_name)
  elseif opts.move_streams then
    move_streams(sink.sink_name)
  end
  if opts.prime or sink.state == "SUSPENDED" then
    M.prime_sink(sink.sink_name)
  end
  return true, sink.sink_name
end

local function split_tabs(line)
  local fields = {}
  for part in (line .. "\t"):gmatch("(.-)\t") do
    fields[#fields + 1] = part
  end
  return fields
end

M.MEDIA_FORMAT = "{{playerName}}\t{{playerInstance}}\t{{status}}\t{{title}}\t" ..
  "{{artist}}\t{{album}}\t{{mpris:artUrl}}\t{{mpris:length}}\t{{position}}"

-- Pick the most relevant MPRIS player across all apps (Firefox's media
-- bridge, Celluloid/VLC, etc.): a playing player wins, then the most
-- recently reported paused one with track metadata.
function M.media_from_output(out)
  local empty = {
    available = false, status = "Stopped", title = "", artist = "",
    album = "", player = "", player_id = "", art_url = "",
    length_us = 0, position_us = 0,
  }
  if not out or trim(out) == "" then return empty end

  local best, best_rank = nil, -1
  for line in (out .. "\n"):gmatch("(.-)\n") do
    if line ~= "" then
      local f = split_tabs(line)
      local candidate = {
        player = trim(f[1]),
        player_id = trim(f[2]),
        status = trim(f[3]),
        title = trim(f[4]),
        artist = trim(f[5]),
        album = trim(f[6]),
        art_url = trim(f[7]),
        length_us = tonumber(trim(f[8])) or 0,
        position_us = tonumber(trim(f[9])) or 0,
      }
      if candidate.player_id == "" then candidate.player_id = candidate.player end
      local has_meta = candidate.title ~= "" or candidate.artist ~= "" or
        candidate.album ~= ""
      local rank = -1
      if candidate.status == "Playing" then
        rank = 4
      elseif candidate.status == "Paused" and has_meta then
        rank = 3
      elseif candidate.status == "Paused" then
        rank = 2
      elseif has_meta then
        rank = 1
      end
      if rank > best_rank then
        best, best_rank = candidate, rank
      end
    end
  end
  if not best then return empty end
  best.available = true
  return best
end

function M.media()
  return M.media_from_output(read_cmd("LC_ALL=C playerctl -a metadata --format " ..
    U.shell_quote(M.MEDIA_FORMAT) .. " 2>/dev/null"))
end

function M.media_action(action, player_id)
  local allowed = {
    previous = true, next = true, stop = true,
    ["play-pause"] = true, play = true, pause = true,
  }
  local cli_action = ({ previous = "previous", next = "next", stop = "stop",
    ["play-pause"] = "play-pause", play = "play", pause = "pause" })[action]
  if not cli_action then return false end
  local target = player_id
  if not target or target == "" then
    local media = M.media()
    if not media.available or media.player_id == "" then return false end
    target = media.player_id
  end
  return run("playerctl --player=" .. U.shell_quote(target) .. " " ..
    cli_action .. " 2>/dev/null")
end

return M
