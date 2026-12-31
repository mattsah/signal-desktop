-- `signal-de-menu`: Fuzzel-based GUIs for Signal Desktop (TUI-styled, one visual language).
local S = require("signal")
local C = require("cli.init")
local U = require("signal.util")
local Apps = require("signal.apps")

local M = {}

-- Launch GUI programs detached so reloading Waybar (which spawns this menu)
-- never kills apps opened from it.
local launch = U.spawn_detached

local function open_settings(page)
  -- No explicit page means "reopen where I left off"; the old waybar command
  -- passed "about" for that default, so treat it as no request as well.
  if page == "about" or page == "" then page = nil end
  local helper = U.which("signal-de-settings") or S.ROOT .. "/bin/signal-de-settings"
  local cmd = U.shell_quote(helper)
  if page then cmd = cmd .. " " .. U.shell_quote(page) end
  launch(cmd)
end

local function defaults_menu()
  local choices, by_label = {}, {}
  for _, role in ipairs(Apps.roles()) do
    local id = Apps.get(role.id)
    local e = id and Apps.find(id)
    local label = role.label .. "  ·  " .. (e and e.name or id or "Not set")
    choices[#choices + 1] = label
    by_label[label] = role.id
  end
  local choice = C.fuzzel_pick("Default Applications > ", choices)
  if not choice then return end
  local role = by_label[choice]
  if not role then return end
  local ok, err = Apps.launch(role)
  if not ok then C.notify("Could not launch " .. role .. ": " .. tostring(err)) end
end

local function main_menu()
  local choice = C.fuzzel_pick("Signal > ", {
    "Applications", "Default Applications", "Terminal", "Settings", "Power", "Network",
    "Reload Signal", "Screenshot Area", "Show Keybindings",
  })
  if not choice then return end
  if choice == "Applications" then launch(U.shell_quote(U.which("fuzzel") or "fuzzel"))
  elseif choice == "Default Applications" then defaults_menu()
  elseif choice == "Terminal" then
    local ok = Apps.launch("terminal")
    if not ok then
      local term = U.which("alacritty-sde") or
        (U.exists(S.LOCAL_BIN .. "/alacritty-sde") and (S.LOCAL_BIN .. "/alacritty-sde")) or
        U.which("alacritty") or U.which("foot") or "alacritty-sde"
      launch(U.shell_quote(term))
    end
  elseif choice == "Settings" then open_settings()
  elseif choice == "Power" then M.power()
  elseif choice == "Network" then M.network()
  elseif choice == "Reload Signal" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-reload"))
  elseif choice == "Screenshot Area" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-screenshot"))
  elseif choice == "Show Keybindings" then launch("niri-sde msg action show-hotkey-overlay") end
end

local function windows_menu()
  local jqprog = '.[] | [.id, (.app_id // ""), (.title // "")] | @tsv'
  local ok, _, tsv = U.run("niri-sde msg --json windows 2>/dev/null | jq -r " .. U.shell_quote(jqprog),
                           { log = "/dev/null" })
  if not ok then C.exit_error("signal-de-menu: could not query Niri windows", 1) end
  local entries, by_label, counts = {}, {}, {}
  for line in (tsv .. "\n"):gmatch("(.-)\n") do
    local id, app, title = line:match("^(%d+)\t([^\t]*)\t(.*)$")
    if id then
      local base = title ~= "" and title or (app ~= "" and app or ("Window " .. id))
      local n = (counts[base] or 0) + 1
      counts[base] = n
      local label = n == 1 and base or (base .. " (" .. n .. ")")
      entries[#entries + 1] = label
      by_label[label] = id
    end
  end
  if #entries == 0 then
    C.notify("No open windows")
    return
  end
  local choice = C.fuzzel_pick("Windows > ", entries)
  if not choice then return end
  local id = by_label[choice]
  if id then U.run("niri-sde msg action focus-window --id " .. id, { log = "/dev/null" }) end
end

local function power()
  launch(U.shell_quote(S.ROOT .. "/bin/signal-de-power"))
end

local function network()
  local choice = C.fuzzel_pick("Network > ", {
    "Wi-Fi Networks", "Network Settings", "Bluetooth Settings",
    "Toggle Wi-Fi", "Bluetooth Devices",
  })
  if not choice then return end
  if choice == "Wi-Fi Networks" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-wifi"))
  elseif choice == "Network Settings" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-settings") .. " " .. U.shell_quote("network"))
  elseif choice == "Bluetooth Settings" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-settings") .. " " .. U.shell_quote("bluetooth"))
  elseif choice == "Toggle Wi-Fi" then
    local nmcli = U.which("nmcli")
    if nmcli and U.run(nmcli .. " radio wifi toggle", { log = "/dev/null" }) then
      C.notify("Wi-Fi toggled")
    else
      C.notify("nmcli unavailable")
    end
  elseif choice == "Bluetooth Devices" then
    launch(U.shell_quote(S.ROOT .. "/bin/signal-de-bluetooth"))
  end
end

M.open_settings = open_settings
M.windows = windows_menu
M.power = power
M.network = network
M.defaults = defaults_menu

local function open_launcher(query, scope)
  local cmd = "exec " .. U.shell_quote(S.ROOT .. "/bin/signal-de-overview")
  if query and query ~= "" then
    cmd = cmd .. " --query " .. U.shell_quote(query)
  end
  if scope and scope ~= "" then
    cmd = cmd .. " --scope " .. U.shell_quote(scope)
  end
  os.execute(cmd)
end

M.main = function(args)
  local name = args[1] or "main"
  if name == "main" then open_launcher("", "")
  elseif name == "settings" then open_settings(args[2])
  elseif name == "windows" then open_launcher("", "windows")
  elseif name == "power" then power()
  elseif name == "network" then open_launcher("network", "")
  elseif name == "defaults" then open_launcher("", "apps")
  elseif name == "launch" then
    local ok, err = Apps.launch(args[2] or "terminal")
    if not ok then C.exit_error("signal-de-menu: " .. tostring(err), 1) end
  else C.exit_error("signal-de-menu: unknown menu '" .. name .. "' (main|settings|windows|power|network|defaults|launch)", 2) end
end

return M
