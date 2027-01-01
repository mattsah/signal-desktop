-- Single source of truth for Signal's dependencies and their build recipes.
-- Every dependency has a source: upstream tarballs for things Debian trixie lacks,
-- and Debian source packages (apt-get source --print-uris) for everything else.
local M = {}

M.NIRI_VERSION = os.getenv("SIGNAL_NIRI_VERSION") or "v26.04"
M.ALACRITTY_VERSION = os.getenv("SIGNAL_ALACRITTY_VERSION") or "v0.17.0"
M.RUSTUP_VERSION = os.getenv("SIGNAL_RUSTUP_VERSION") or "1.29.4"
M.NIRI_BIN = "/usr/local/bin/niri-sde"
M.ALACRITTY_BIN = "/usr/local/bin/alacritty-sde"
M.REGREET_VERSION = os.getenv("SIGNAL_REGREET_VERSION") or "0.5.0"
M.REGREET_BIN = "/usr/local/bin/regreet-sde"
M.GTKLOCK_VERSION = os.getenv("SIGNAL_GTKLOCK_VERSION") or "4.0.0"
M.GTKLOCK_BIN = "/usr/local/bin/gtklock-sde"
M.XWAYLAND_SATELLITE_VERSION = os.getenv("SIGNAL_XWAYLAND_SATELLITE_VERSION") or "v0.8.3"

-- Minimal toolchain and base utilities needed to download, verify and extract
-- sources. Essential packages are still listed explicitly so dependency checks
-- do not rely on whatever a minimal Debian image happens to provide.
M.bootstrap = {
  "build-essential", "dpkg-dev", "patch", "pkg-config", "curl", "git",
  "ca-certificates", "lua5.4", "coreutils", "findutils", "grep", "sed",
  "tar", "gzip", "libc-bin",
}

local function host_arch()
  local p = io.popen("uname -m 2>/dev/null")
  if not p then return nil end
  local out = p:read("*l")
  p:close()
  return out
end

-- Official rustup-init binary (pinned version/checksum for supported hosts).
function M.rustup_item()
  local arch = host_arch()
  local targets = {
    x86_64 = "x86_64-unknown-linux-gnu",
    amd64 = "x86_64-unknown-linux-gnu",
    aarch64 = "aarch64-unknown-linux-gnu",
    arm64 = "aarch64-unknown-linux-gnu",
  }
  local target = targets[arch or ""]
  if not target then
    return nil, "unsupported architecture for rustup: " .. tostring(arch)
  end
  local sha
  if M.RUSTUP_VERSION == "1.29.4" and target == "x86_64-unknown-linux-gnu" then
    sha = "dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13"
  end
  return {
    name = "rustup-init",
    version = M.RUSTUP_VERSION,
    target = target,
    url = "https://static.rust-lang.org/rustup/archive/" .. M.RUSTUP_VERSION ..
          "/" .. target .. "/rustup-init",
    archive = "rustup-init-" .. M.RUSTUP_VERSION .. "-" .. target,
    sha = sha,
    kind = "toolchain",
  }
end

-- Wayland desktop runtime (all in Debian trixie stable).
M.runtime = {
  "waybar", "fuzzel", "mako-notifier", "foot", "gtklock", "swayidle", "lxpolkit",
  "grim", "slurp", "wl-clipboard", "brightnessctl", "playerctl",
  "pavucontrol", "libnotify-bin", "network-manager", "bluez",
  -- PipeWire/WirePlumber audio stack: wpctl (wireplumber), pactl
  -- (pulseaudio-utils), PulseAudio compatibility (pipewire-pulse), ALSA and
  -- Bluetooth codecs.
  "pipewire", "pipewire-pulse", "pipewire-alsa", "wireplumber",
  "libspa-0.2-bluetooth", "pulseaudio-utils",
  "xdg-desktop-portal", "xdg-desktop-portal-gtk", "xdg-desktop-portal-gnome",
  "gnome-keyring", "glib-networking",
  "swaybg", "imagemagick", "jq", "fonts-font-awesome",
  "fonts-material-design-icons-iconfont", "fontconfig", "unzip", "xz-utils",
  "fd-find",
  "xwayland", "lua5.3", "lua-lgi", "gir1.2-gtklayershell-0.1",
  "gir1.2-gtk-3.0", "libglib2.0-bin", "dconf-gsettings-backend",
  "gsettings-desktop-schemas",
  -- Desktop integration commands used by the scripts and settings surfaces.
  "xdg-utils", "desktop-file-utils", "gtk-update-icon-cache",
  "procps", "util-linux", "systemd", "dbus-user-session", "passwd", "acl",
  -- Online accounts (GNOME Online Accounts + standalone GTK sign-in UI) and
  -- Evolution Data Server backends for calendars/mail, without GNOME Shell,
  -- GNOME Control Center or the Evolution application.
  "gnome-online-accounts", "gnome-online-accounts-gtk",
  "evolution-data-server", "evolution-ews-core",
  "gir1.2-goa-1.0", "gir1.2-ecal-2.0", "gir1.2-edataserver-1.2",
  "gir1.2-camel-1.2", "gir1.2-ical-3.0",
  -- Version control for Update Signal and upstream source recipe checks.
  "git",
}

-- Native build dependencies for Niri v26.04.
M.niri_build = {
  "gcc", "clang", "pkg-config", "libudev-dev", "libgbm-dev",
  "libxkbcommon-dev", "libegl-dev", "libwayland-dev", "libinput-dev",
  "libdbus-1-dev", "libsystemd-dev", "libseat-dev", "libpipewire-0.3-dev",
  "libpango1.0-dev", "libdisplay-info-dev",
}

-- Native build dependencies for Alacritty (Wayland-only, no Python).
M.alacritty_build = {
  "cmake", "g++", "pkg-config", "libfontconfig1-dev", "libfreetype-dev",
  "libxkbcommon-dev", "libwayland-dev", "wayland-protocols",
  "ncurses-bin",
}

-- Native build dependencies for the Signal lock screen (gtklock source recipe).
M.lock_build = {
  "debhelper", "meson", "ninja-build", "libgtk-3-dev",
  "libgtk-session-lock-dev", "libpam0g-dev", "libwayland-dev",
  "libaudit-dev", "scdoc",
}

-- Native build dependencies for xwayland-satellite (rootless XWayland bridge).
M.xwayland_build = {
  "clang", "pkg-config", "libxcb1-dev", "libxcb-cursor-dev", "libxcb-util-dev",
}

-- Upstream sources that are not packaged in Debian stable.
M.upstream = {
  niri = {
    name = "Niri",
    version = M.NIRI_VERSION,
    url = "https://github.com/niri-wm/niri/archive/refs/tags/" .. M.NIRI_VERSION .. ".tar.gz",
    archive = "niri-" .. M.NIRI_VERSION .. ".tar.gz",
    srcdir = "niri-" .. M.NIRI_VERSION:gsub("^v", ""),
    purpose = "Wayland compositor",
    kind = "upstream",
  },
  alacritty = {
    name = "Alacritty",
    version = M.ALACRITTY_VERSION,
    url = "https://github.com/alacritty/alacritty/archive/refs/tags/" .. M.ALACRITTY_VERSION .. ".tar.gz",
    archive = "alacritty-" .. M.ALACRITTY_VERSION .. ".tar.gz",
    srcdir = "alacritty-" .. M.ALACRITTY_VERSION:gsub("^v", ""),
    purpose = "terminal emulator (live config reload)",
    sha = M.ALACRITTY_VERSION == "v0.17.0"
      and "38d6527d346cda5c6049332a1f3338a89ea66cd7981b54d4c3ce801b392496f8" or nil,
    kind = "upstream",
  },
  xwayland_satellite = {
    name = "xwayland-satellite",
    version = M.XWAYLAND_SATELLITE_VERSION,
    url = "https://github.com/Supreeeme/xwayland-satellite/archive/refs/tags/" ..
      M.XWAYLAND_SATELLITE_VERSION .. ".tar.gz",
    archive = "xwayland-satellite-" .. M.XWAYLAND_SATELLITE_VERSION:gsub("^v", "") .. ".tar.gz",
    srcdir = "xwayland-satellite-" .. M.XWAYLAND_SATELLITE_VERSION:gsub("^v", ""),
    purpose = "rootless XWayland bridge (X11-only apps like DaVinci Resolve)",
    sha = M.XWAYLAND_SATELLITE_VERSION == "v0.8.3"
      and "8b32873d7d740143ce9efa3cfb43c17d0176b89d2e8ffaa497db709f154fc478" or nil,
    kind = "upstream",
  },
  regreet = {
    name = "ReGreet",
    version = M.REGREET_VERSION,
    url = "https://github.com/rharish101/ReGreet/archive/refs/tags/" .. M.REGREET_VERSION .. ".tar.gz",
    archive = "regreet-" .. M.REGREET_VERSION .. ".tar.gz",
    srcdir = "ReGreet-" .. M.REGREET_VERSION,
    purpose = "graphical greetd login screen (GTK4/libadwaita)",
    sha = M.REGREET_VERSION == "0.5.0"
      and "7e26799dffdede183fc62d12aedbda5fea92d7d9802a180755d8a1d1fd93f2f7" or nil,
    kind = "upstream",
  },
  gtklock = {
    name = "gtklock",
    version = M.GTKLOCK_VERSION,
    url = "https://github.com/jovanlanik/gtklock/archive/refs/tags/v" .. M.GTKLOCK_VERSION .. ".tar.gz",
    archive = "gtklock-" .. M.GTKLOCK_VERSION .. ".tar.gz",
    srcdir = "gtklock-" .. M.GTKLOCK_VERSION,
    purpose = "Signal lock screen (GTK3/ext-session-lock, source-patched geometry)",
    sha = M.GTKLOCK_VERSION == "4.0.0"
      and "db20bf27bd5dd01901ea1753c89c170777dd7cf8fca19130cf90f5f4e3fb9633" or nil,
    kind = "upstream",
  },
  source_sans = {
    name = "Source Sans Pro",
    version = "2.045R-ro/1.095R-it",
    url = "https://github.com/adobe-fonts/source-sans/releases/download/" ..
      "2.045R-ro/1.095R-it/source-sans-pro-2.045R-ro-1.095R-it.zip",
    archive = "source-sans-pro-2.045R-ro-1.095R-it.zip",
    purpose = "Signal interface font",
    sha = "5f090b821e117f452ef399c3c1b8b244c1647728a1e901c4d167cbf7fc298ab6",
    kind = "font",
  },
  source_code_pro_nerd = {
    name = "Source Code Pro Nerd Font",
    version = "v3.5.1",
    url = "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/SourceCodePro.tar.xz",
    archive = "SourceCodePro.tar.xz",
    purpose = "Signal terminal font with Nerd Font glyphs",
    sha = "50ead7bb7addce27cf4b55f4fffb669b5f1899fece675fad623a2a75a478c8c7",
    kind = "font",
  },
}

function M.all_packages()
  local seen, out = {}, {}
  for _, group in ipairs({ M.bootstrap, M.runtime, M.niri_build, M.alacritty_build, M.lock_build,
                           M.xwayland_build }) do
    for _, pkg in ipairs(group) do
      if not seen[pkg] then
        seen[pkg] = true
        out[#out + 1] = pkg
      end
    end
  end
  return out
end

function M.upstream_list()
  return {
    M.upstream.niri, M.upstream.alacritty, M.upstream.xwayland_satellite,
    M.upstream.regreet, M.upstream.gtklock, M.upstream.source_sans,
    M.upstream.source_code_pro_nerd,
  }
end

return M
