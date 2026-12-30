-- Diagnostics for the Signal Desktop session.
local S = require("signal")
local U = require("signal.util")
local D = require("signal.deps")

local M = {}

local function line(label, value, out)
  out[#out + 1] = string.format("%-34s %s", label, tostring(value))
end

local function status(label, ok, out)
  line(label, ok and "✓" or "✗", out)
end

function M.report()
  local out = {}
  local cfg = S.CONFIG_HOME
  line("Signal Desktop — check", "", out)
  line("Project root", S.ROOT, out)
  local osrelease = U.read("/etc/os-release") or ""
  line("OS", (osrelease:match("PRETTY_NAME=\"([^\"]+)\"") or "unknown"), out)
  local _, _, kernel = U.run("uname -r", { log = "/dev/null" })
  line("Kernel", kernel:gsub("%s+$", ""), out)
  line("Session type", os.getenv("XDG_SESSION_TYPE") or "unknown", out)
  line("XDG_CURRENT_DESKTOP", os.getenv("XDG_CURRENT_DESKTOP") or "unset", out)
  out[#out + 1] = ""
  out[#out + 1] = "Components:"
  for _, cmd in ipairs({ "niri-sde", "waybar", "fuzzel", "mako", "alacritty-sde", "gtklock", "swayidle", "lxpolkit" }) do
    status(cmd, U.which(cmd) ~= nil, out)
  end
  status("niri opacity-fade patch", require("signal.build").niri_patched(), out)
  status("alacritty source build " .. D.ALACRITTY_VERSION, require("signal.build").alacritty_current(), out)
  status("grim + slurp", U.which("grim") ~= nil and U.which("slurp") ~= nil, out)
  status("swaybg (wallpaper)", U.which("swaybg") ~= nil or U.exists(S.LOCAL_BIN .. "/swaybg"), out)
  line("Rust toolchain", require("signal.build").rust_version() or "not found", out)
  status("rustup", U.which("rustup") ~= nil or U.exists(S.HOME .. "/.cargo/bin/rustup"), out)
  out[#out + 1] = ""
  out[#out + 1] = "User config:"
  local files = {
    S.THEME_CONF,
    cfg .. "/niri/config.kdl",
    cfg .. "/waybar/config.jsonc",
    cfg .. "/waybar/style.css",
    cfg .. "/alacritty/alacritty.toml",
    cfg .. "/gtk-3.0/settings.ini",
    S.GREETD_DIR .. "/regreet.toml",
  }
  for _, path in ipairs(files) do
    if U.exists(path) then line(path, "present", out)
    else line(path, "✗ missing", out) end
  end
  out[#out + 1] = ""
  out[#out + 1] = "System integration:"
  local session = require("signal.session")
  status("GDM session file", U.exists(session.SESSION_FILE), out)
  status("niri-session (systemd)", U.exists(session.NIRI_SESSION), out)
  status("portal config", U.exists(session.PORTAL_FILE), out)
  status("portal user override", U.exists(S.CONFIG_HOME .. "/xdg-desktop-portal/niri-portals.conf"), out)
  status("bin symlinks", U.is_link(S.LOCAL_BIN .. "/signal-de"), out)
  out[#out + 1] = ""
  out[#out + 1] = "Theme:"
  local t = require("signal.theme").load()
  line("source", t.theme_mode, out)
  line("appearance", t.appearance, out)
  line("preset", t.name, out)
  line("accent", t.accent, out)
  line("background", t.bg, out)
  line("wallpaper", tostring(t.wallpaper), out)
  if t.auto_error then line("auto theme error", tostring(t.auto_error), out) end
  local passed, total = 0, 0
  for _, row in ipairs(require("signal.autotheme").audit(t)) do
    total = total + 1
    if row.ok then passed = passed + 1 end
  end
  line("contrast checks", string.format("%d/%d WCAG pass", passed, total), out)
  out[#out + 1] = ""
  out[#out + 1] = "Live Signal session:"
  local socket = os.getenv("NIRI_SOCKET")
  if socket and socket ~= "" then
    line("NIRI_SOCKET", socket, out)
    local valid = require("signal.reload").validate(function() end)
    status("niri validate", valid, out)
  else
    line("Status", "not running inside a Signal (Niri) session", out)
  end
  return table.concat(out, "\n")
end

function M.print()
  print(M.report())
end

return M
