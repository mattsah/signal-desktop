-- Preferred applications: the single source of truth for which desktop entries
-- belong to each role and which one we recommend. Roles are ordered by our
-- preference; `preferred = true` marks the curated pick (the app the installer
-- offers for that role). The rest are fallback candidates used for detection
-- and the Settings dropdown, so availability checks and defaults all read one
-- list instead of drifting apart.
--
-- apps.lua owns the *discovery* mechanics (category/MIME matching, XDG default
-- storage, launching); this module only maps roles to their known desktop
-- entries. recommended_apps.lua owns the *install* recipes and stays unchanged.
local M = {}

M.ROLES = {
  {
    id = "terminal",
    label = "Terminal",
    apps = {
      { id = "signal-de-alacritty.desktop", name = "Alacritty (Signal)", preferred = true },
      { id = "Alacritty.desktop", name = "Alacritty" },
      { id = "org.gnome.Console.desktop", name = "GNOME Console" },
      { id = "org.gnome.Terminal.desktop", name = "GNOME Terminal" },
      { id = "org.gnome.Ptyxis.desktop", name = "Ptyxis" },
      { id = "kitty.desktop", name = "kitty" },
      { id = "foot.desktop", name = "foot" },
      { id = "org.wezfurlong.wezterm.desktop", name = "WezTerm" },
      { id = "wezterm.desktop", name = "WezTerm" },
      { id = "terminator.desktop", name = "Terminator" },
      { id = "com.raggesilver.BlackBox.desktop", name = "Black Box" },
      { id = "org.kde.konsole.desktop", name = "Konsole" },
      { id = "konsole.desktop", name = "Konsole" },
      { id = "org.xfce.Terminal.desktop", name = "Xfce Terminal" },
      { id = "debian-xterm.desktop", name = "XTerm" },
    },
  },
  {
    id = "browser",
    label = "Browser",
    apps = {
      -- Gecko family (Firefox forks) first; the recommended pick first.
      { id = "firefox-esr.desktop", name = "Firefox ESR", preferred = true },
      { id = "firefox.desktop", name = "Firefox" },
      { id = "iceweasel.desktop", name = "Iceweasel" },
      { id = "icecat.desktop", name = "GNU IceCat" },
      { id = "librewolf.desktop", name = "LibreWolf" },
      { id = "io.gitlab.librewolf-community.desktop", name = "LibreWolf (Flatpak)" },
      { id = "waterfox.desktop", name = "Waterfox" },
      { id = "net.waterfox.waterfox.desktop", name = "Waterfox (Flatpak)" },
      { id = "floorp.desktop", name = "Floorp" },
      { id = "one.ablaze.floorp.desktop", name = "Floorp (Flatpak)" },
      { id = "zen.desktop", name = "Zen Browser" },
      { id = "app.zen_browser.zen.desktop", name = "Zen Browser (Flatpak)" },
      { id = "mullvadbrowser.desktop", name = "Mullvad Browser" },
      { id = "net.mullvad.MullvadBrowser.desktop", name = "Mullvad Browser (Flatpak)" },
      -- Chromium family (native MPRIS, no bridge needed).
      { id = "chromium.desktop", name = "Chromium" },
      { id = "chromium-browser.desktop", name = "Chromium" },
      { id = "google-chrome.desktop", name = "Google Chrome" },
      { id = "google-chrome-stable.desktop", name = "Google Chrome" },
      { id = "brave-browser.desktop", name = "Brave" },
      { id = "brave.desktop", name = "Brave" },
      { id = "vivaldi-stable.desktop", name = "Vivaldi" },
      { id = "vivaldi.desktop", name = "Vivaldi" },
      { id = "opera.desktop", name = "Opera" },
      { id = "microsoft-edge.desktop", name = "Microsoft Edge" },
      { id = "microsoft-edge-stable.desktop", name = "Microsoft Edge" },
      -- Other WebKit browsers.
      { id = "org.gnome.Epiphany.desktop", name = "GNOME Web" },
      { id = "epiphany.desktop", name = "GNOME Web" },
    },
  },
  {
    id = "files",
    label = "Files",
    apps = {
      { id = "org.gnome.Nautilus.desktop", name = "Files (Nautilus)", preferred = true },
      { id = "nemo.desktop", name = "Nemo" },
      { id = "caja.desktop", name = "Caja" },
      { id = "thunar.desktop", name = "Thunar" },
      { id = "org.xfce.thunar.desktop", name = "Thunar" },
      { id = "pcmanfm.desktop", name = "PCManFM" },
      { id = "pcmanfm-qt.desktop", name = "PCManFM-Qt" },
      { id = "dolphin.desktop", name = "Dolphin" },
      { id = "org.kde.dolphin.desktop", name = "Dolphin" },
    },
  },
  {
    id = "calculator",
    label = "Calculator",
    apps = {
      { id = "org.gnome.Calculator.desktop", name = "GNOME Calculator", preferred = true },
      { id = "gnome-calculator.desktop", name = "GNOME Calculator" },
      { id = "org.kde.kcalc.desktop", name = "KCalc" },
      { id = "kcalc.desktop", name = "KCalc" },
      { id = "qalculate-gtk.desktop", name = "Qalculate!" },
      { id = "galculator.desktop", name = "galculator" },
      { id = "mate-calc.desktop", name = "MATE Calculator" },
      { id = "speedcrunch.desktop", name = "SpeedCrunch" },
    },
  },
  {
    id = "editor",
    label = "Text editor",
    apps = {
      { id = "org.gnome.TextEditor.desktop", name = "GNOME Text Editor", preferred = true },
      { id = "org.xfce.mousepad.desktop", name = "Mousepad" },
      { id = "mousepad.desktop", name = "Mousepad" },
      { id = "org.gnome.gedit.desktop", name = "gedit" },
      { id = "gedit.desktop", name = "gedit" },
      { id = "pluma.desktop", name = "Pluma" },
      { id = "geany.desktop", name = "Geany" },
      { id = "org.kde.kate.desktop", name = "Kate" },
      { id = "kate.desktop", name = "Kate" },
      { id = "code.desktop", name = "Visual Studio Code" },
      { id = "code-oss.desktop", name = "VS Code (OSS)" },
      { id = "codium.desktop", name = "VSCodium" },
      { id = "dev.zed.Zed.desktop", name = "Zed" },
      { id = "io.github.pixdevsapps.Stet.desktop", name = "Stet" },
      { id = "proza.desktop", name = "Proza" },
      { id = "micro.desktop", name = "micro" },
      { id = "nvim.desktop", name = "Neovim" },
      { id = "vim.desktop", name = "Vim" },
      { id = "lvim.desktop", name = "LunarVim" },
    },
  },
  {
    id = "markdown",
    label = "Markdown editor",
    apps = {
      { id = "io.gitlab.ilshat_apps.manuscript.desktop", name = "Manuscript", preferred = true },
      { id = "org.gnome.gitlab.somas.Apostrophe.desktop", name = "Apostrophe" },
      { id = "marktext.desktop", name = "Mark Text" },
      { id = "io.github.marktext.marktext.desktop", name = "Mark Text" },
      { id = "md.obsidian.Obsidian.desktop", name = "Obsidian" },
      { id = "ghostwriter.desktop", name = "ghostwriter" },
    },
  },
  {
    id = "mail",
    label = "Mail",
    apps = {
      { id = "com.flectar.mail.desktop", name = "Flectar Mail", preferred = true },
      { id = "org.gnome.Geary.desktop", name = "Geary" },
      { id = "geary.desktop", name = "Geary" },
      { id = "thunderbird.desktop", name = "Thunderbird" },
      { id = "thunderbird-esr.desktop", name = "Thunderbird" },
      { id = "org.gnome.Evolution.desktop", name = "Evolution" },
      { id = "evolution.desktop", name = "Evolution" },
    },
  },
  {
    id = "calendar",
    label = "Calendar",
    apps = {
      { id = "com.flectar.mail.calendar.desktop", name = "Flectar Calendar", preferred = true },
      { id = "org.gnome.Calendar.desktop", name = "GNOME Calendar" },
      { id = "gnome-calendar.desktop", name = "GNOME Calendar" },
      { id = "org.gnome.Evolution.desktop", name = "Evolution" },
      { id = "evolution.desktop", name = "Evolution" },
      { id = "thunderbird.desktop", name = "Thunderbird" },
      { id = "thunderbird-esr.desktop", name = "Thunderbird" },
      { id = "org.kde.korganizer.desktop", name = "KOrganizer" },
    },
  },
  {
    id = "contacts",
    label = "Contacts",
    apps = {
      { id = "com.flectar.mail.contacts.desktop", name = "Flectar Contacts", preferred = true },
      { id = "org.gnome.Contacts.desktop", name = "GNOME Contacts" },
      { id = "gnome-contacts.desktop", name = "GNOME Contacts" },
      { id = "org.kde.kaddressbook.desktop", name = "KAddressBook" },
      { id = "org.gnome.Evolution.desktop", name = "Evolution" },
      { id = "evolution.desktop", name = "Evolution" },
      { id = "thunderbird.desktop", name = "Thunderbird" },
      { id = "thunderbird-esr.desktop", name = "Thunderbird" },
    },
  },
  {
    id = "images",
    label = "Image viewer",
    apps = {
      { id = "org.gnome.Loupe.desktop", name = "Loupe", preferred = true },
      { id = "org.gnome.eog.desktop", name = "Eye of GNOME" },
      { id = "eog.desktop", name = "Eye of GNOME" },
      { id = "org.gnome.gThumb.desktop", name = "gThumb" },
      { id = "gthumb.desktop", name = "gThumb" },
      { id = "org.gnome.Shotwell-Viewer.desktop", name = "Shotwell Viewer" },
      { id = "org.gnome.Shotwell.desktop", name = "Shotwell" },
      { id = "org.xfce.ristretto.desktop", name = "Ristretto" },
      { id = "ristretto.desktop", name = "Ristretto" },
      { id = "nomacs.desktop", name = "nomacs" },
      { id = "qimgv.desktop", name = "qimgv" },
      { id = "imv.desktop", name = "imv" },
      { id = "feh.desktop", name = "feh" },
    },
  },
  {
    id = "music",
    label = "Music player",
    apps = {
      { id = "io.bassi.Amberol.desktop", name = "Amberol", preferred = true },
      { id = "io.github.celluloid_player.Celluloid.desktop", name = "Celluloid" },
      { id = "org.gnome.Rhythmbox3.desktop", name = "Rhythmbox" },
      { id = "org.gnome.Music.desktop", name = "GNOME Music" },
      { id = "org.gnome.Lollypop.desktop", name = "Lollypop" },
      { id = "lollypop.desktop", name = "Lollypop" },
      { id = "audacious.desktop", name = "Audacious" },
      { id = "vlc.desktop", name = "VLC" },
      { id = "org.kde.elisa.desktop", name = "Elisa" },
      { id = "elisa.desktop", name = "Elisa" },
    },
  },
  {
    id = "video",
    label = "Video player",
    apps = {
      { id = "org.gnome.Showtime.desktop", name = "Showtime", preferred = true },
      { id = "io.github.celluloid_player.Celluloid.desktop", name = "Celluloid" },
      { id = "org.gnome.Totem.desktop", name = "Videos (Totem)" },
      { id = "vlc.desktop", name = "VLC" },
      { id = "mpv.desktop", name = "mpv" },
      { id = "org.kde.haruna.desktop", name = "Haruna" },
      { id = "haruna.desktop", name = "Haruna" },
    },
  },
}

local by_id = {}
for _, role in ipairs(M.ROLES) do by_id[role.id] = role end

-- Role definition by id, or nil.
function M.role(id)
  return by_id[id]
end

function M.roles()
  return M.ROLES
end

-- Ordered desktop-entry ids for a role (preferred pick first when present,
-- otherwise the order they are listed).
function M.ids(role_id)
  local role = by_id[role_id]
  if not role then return {} end
  local out = {}
  for _, app in ipairs(role.apps) do out[#out + 1] = app.id end
  return out
end

-- The curated preferred desktop-entry id for a role, or nil when unset.
function M.preferred_id(role_id)
  local role = by_id[role_id]
  if not role then return nil end
  for _, app in ipairs(role.apps) do
    if app.preferred then return app.id end
  end
  return nil
end

-- Human-readable name for a known desktop-entry id, or nil.
function M.name_for(role_id, desktop_id)
  local role = by_id[role_id]
  if not role then return nil end
  for _, app in ipairs(role.apps) do
    if app.id == desktop_id then return app.name end
  end
  return nil
end

return M
