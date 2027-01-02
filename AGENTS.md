# Signal Desktop — contributor guide

Signal is a cohesive Wayland desktop for Debian stable: a patched Niri
compositor, themed Waybar panel, custom Cairo/Pango panels, a wallpaper-driven
theme engine, and a GTK3 settings app sharing one palette, type scale, and
layout language.

## Rules

- **One scope at a time; use branches.** Start each feature, bugfix, or chore
  on its own branch (`feature/...`, `bugfix/...`, `chore/...`) from `main`.
  Never merge a branch into `main` or delete it until the user explicitly says
  the feature/branch is done and approves the merge; leave it checked out for
  their review. Do not stack unrelated requests on `main` or an active branch:
  if the user adds another feature or bug while a branch is in progress, call
  out the scope creep and hold it for a separate branch instead of bundling it.
  Keep commits focused and don't let the user (or yourself) expand the current
  branch's scope.
- **No Python** in project code. Helpers and commands are extensionless Lua
  executables with `#!` lines; `install` is the only bash script (bootstrap).
- **No bash helper or shell script files.** Thin `bin/signal-de-*` entry points
  locate the repository and re-exec the Lua implementation.
- **Source tree stays read-only at runtime.** Generated configs, caches,
  themes, and state live under XDG paths (`~/.config`, `~/.local/share`,
  `~/.cache`, `~/.signal-de-login-bg`).
- **Download dependencies first.** `./signal install` fetches pinned dependency
  sources into `~/.cache/signal-de/deps/` before building; every dependency has a
  source recipe. Runtime skips satisfied components; `--rebuild` forces source
  builds. Never delete Cargo target caches if fast rebuilds matter.
- **Never remove user-installed packages.** Installers may install/update
  selected components and switch display managers; purges are explicit opt-in
  maintenance.
- **Modular, self-contained, removable components.** Keep each app/feature in
  its own modules, templates, static configs, and source recipe, with explicit
  dependencies rather than hidden coupling. Declare everything Signal installs
  (binaries, configs, desktop entries, owned files/dirs) through the central
  manifest/feature specs so unselecting or removing a component cleans up its
  artifacts and stale MIME defaults. Never delete user data or settings;
  migrations for removed components are one-time pre-manifest cleanup only.
- **Clean terminal installer.** Styled Lua terminal UI with steps, progress,
  prompts, and per-step logs — no raw command stream or curses TUI.
- **Portable defaults only.** No personal paths, usernames, wallpapers, or
  machine-specific preferences in tracked files (`theme/theme.conf.default`,
  templates under `config/`).
- **Focus settings on preferences, not trivia.** Avoid clutter; keep behaviour
  deterministic and consistent across surfaces.
- **Do not blindly test destructive/session-critical actions** (lock, logout,
  suspend, reboot/shutdown, network toggles). Prefer dry runs and isolated
  previews.
- **Keep docs current.** `README.md` stays high-level and welcoming; this file
  records rules, architecture, and contributor conventions. `COPYRIGHT` tracks
  the project copyright and every third-party asset, bundled/generated theme,
  pinned source, patch, recommended source app, font, and license; update it
  whenever those components or their provenance change, and keep upstream
  license texts with distributed assets.

## Layout

```text
config/             templates (*.tmpl) and static defaults
theme/              theme.conf.default and default identity
lib/signal/         shared core modules and path/theme helpers
lib/cli/            command implementations
lib/installer/      installer UI and orchestration
lib/<app>/          feature UIs (settings, overview, media, wifi, ...)
bin/                executable commands (signal-de, sde, signal-de-theme, ...)
patches/            pinned patches for source-built components
assets/             bundled icon theme archive
```

Runtime locations (never in the source tree):

- `~/.config/signal-de/theme.conf` — user theme, layout, appearance, options.
- `~/.config/signal-de/theme.auto.conf` — generated wallpaper palette cache.
- `~/.config/signal-de/` — prefs/state (`apps.conf`, `accounts.json`,
  `flectar-theme.conf`, `firefox/userChrome.css`, `gimp.css`, wallpapers).
- `~/.config/{niri,waybar,fuzzel,mako,foot,alacritty}/signal-de/` — managed
  core theme/config files (updated safely); wrappers/main files in the app
  config dirs are user-owned and include/import the managed core. Niri user
  overrides live in `~/.config/niri/custom/*.kdl`.
- `~/.config/{kitty,gtk-3.0,gtk-4.0,gtklock}/` — runtime configs (`kitty.conf`
  includes generated `signal-de-theme.conf`; GTK/gtklock outputs are fully
  generated).
- `~/.local/share/fonts/` — pinned Source Sans Pro and Source Code Pro Nerd
  Font Mono bundles.
- `~/.local/share/themes/{Signal-Dark,Signal-Light}/` — generated GTK3 themes.
- `~/.signal-de-login-bg/` — world-readable login wallpaper, avatar, and greetd
  files (mode 755/644 so `_greetd` can read them).
- `~/.cache/signal-de/` — deps, Cargo target caches, logs, thumbnails, palettes,
  generated helper binaries, the cloned Wallz wallpaper collection
  (`~/.cache/signal-de/wallz`), and the hidden wallpaper library
  (`~/.cache/signal-de/wallpaper-library`, content-hash filenames tracked by
  `~/.config/signal-de/wallpapers.list`; no directory auto-scanning). Wallz
  thumbnails live under `~/.cache/signal-de/wallz-thumbs/<version>/`.

## Core conventions

- **Commands:** `bin/signal-de-<name>` delegates to `lib/cli/<name>.lua`;
  `bin/signal-de` dispatches `signal-de <subcmd>` (and `sde`/`sde-*` are short aliases). GTK3/lua-lgi bin entry points run directly under
  `#!/usr/bin/env lua5.3` and call `signal.gtk_launcher.run({ cmd, cli, label, log, ... })` (which still supports a Lua 5.4 fallback re-exec with the resolved `SIGNAL_ROOT`); do not add a shell/Lua 5.4 wrapper hop. `S.VERSION` is lazy and must not spawn git during normal UI startup.
- **Core modules:** `lib/signal/<topic>.lua` expose pure functions; UI in
  `lib/<app>/gui.lua`; CLI glue in `lib/cli/<name>.lua`.
- **Parser conventions:** run external tools with `LC_ALL=C` and prefer
  structured/JSON output with a fallback. Keep pure parsing functions exposed
  for fixture tests. In `pactl` JSON, a card's `properties["object.id"]` matches
  a sink's `properties["device.id"]`; card `index` is only the PulseAudio
  module id. For Niri display info, prefer JSON current mode and fall back to
  logical dimensions.
- **Templates:** `.tmpl` files under `config/<app>/` render through
  `lib/signal/theme.lua`; generated files carry a generated-by-signal-de-theme
  header and are never edited by hand.
- **Managed core + user overlays:** Generated app theme/template outputs live
  under the app's `signal-de/` directory. User-facing wrapper/overlay files are
  created once (or migrated from old generated files) and never overwritten;
  options/overrides go there and are included/imported after managed core.
- **Static configs:** Niri static fragments come from
  `config/niri/{bindings,layout,window-rules,autostart}.kdl` and are copied into
  `~/.config/niri/signal-de/` as managed core on each install; user overrides
  live in `~/.config/niri/custom/*.kdl`, included last. Legacy
  `~/.config/niri/{layout,window-rules,bindings,autostart}.kdl` are migrated:
  stock copies move into managed core (upgrading added lines), customized
  copies are preserved as `custom/<name>.kdl` with managed core for that
  section paused via a marker until the user reconciles it.
- **Descriptions/help:** clear sentence case, concise labels, no all-caps.
  CLIs support `--help` and prefix errors with the command name.
- **Keyboard-control hints:** descriptions lowercase, keys in brackets and
  lowercase too (`[space] toggle`, `[enter] confirm`, `[esc] close`,
  `[super+p] settings`). On list screens, show controls only in the footer
  below the list, never in the title.
- **Feature detection and optional templates:** register feature specs in
  `lib/signal/features.lua` (`binaries`, `paths`, `config_paths`, `detect`,
  `templates`, `outputs`); use `Features.available(id)`,
  `Features.template_enabled(src)` and `Features.output_enabled(key)` instead
  of scattered `U.which`/path checks. Settings must hide/omit controls for
  unavailable features, session setup must not write configs for absent apps,
  and theme rendering must skip optional templates/outputs when unavailable.
  `M.register` supports pluggable/merged detectors for tests and extensions.
- **Theme pipeline:** rebuild/reload through `theme.render()` and
  `signal.reload` (settings apply, CLI reload, installer, wallpaper workers).
  To add an app template: add `config/<app>/...tmpl`, register it in the
  matching `TEMPLATES` entry and `features.lua`, then guard settings/actions
  with `Features.available`; never write generated runtime files directly.
  When adding an app config, write managed theme output under the app's
  `signal-de/` directory and create a one-time user wrapper/overlay that
  includes/imports it (with migration from old wholly generated files), rather
  than overwriting user-editable files. `display.outputs()` persists
  `~/.config/signal-de/outputs.json` only when its content changes (the theme
  cache keys on that file's metadata); UI geometry reads the cached snapshot
  via `{ cached = true }`, and `display-watch` refreshes the cache on hot-plug.

## Installer rules

- `install` is bash bootstrap only; orchestration is `lib/installer/main.lua`
  with `title`/`detail`/`make` step definitions. Heavy recipes live in
  `build.lua`, `download.lua`, `deps.lua`, `fonts.lua`, `session.lua`, and
  `login_manager.lua`.
- **Question order:** installation plan → proceed question → recommended-app
  selection → browser-integration question (only if Firefox needs it) →
  sudo authentication (when needed) → check-marked step block →
  completion summary/next steps. All questions finish before any step result
  is printed.
- **Step block:** a single contiguous block of zero-padded step lines with
  checkmarks/failures and no blank lines between them; one blank line before
  and after the block. Step counters always zero-pad single digits (`01/14`).
  Step titles are padded to the longest step title so the elapsed-seconds
  column lines up (M:SS with 2-digit seconds, minutes up to 3 digits,
  right-aligned to that width);
  the step summary prints on the line beneath the title, indented to the
  title column (same shape as plan descriptions). While a step runs, the
  spinner/counter/title/elapsed and progress bar/pct share the header line
  and the live progress detail is shown on the line beneath (same indent),
  replaced by the summary when the step completes.
- **Item layout:** numbered items zero-pad numbers (`01`, `02`, …); title on
  the first line, description on the line beneath in dim color. No blank lines
  between items; keep consistent blank lines around titles, sections, and
  question answers.
- **Recommended apps UI:** no column header. First line is tabular
  `Application  Role  Source`; second line is description only. Roles all use
  one consistent cyan color; sources use `apt` blue, `source` red, `cargo`
  yellow. Custom selector uses the same columns/colors and numbered rows; its
  title has no controls, and controls appear only in the footer.
- **Recommended apps behavior:** one curated app per role with multi-role
  support (Flectar covers mail/calendar/contacts; ReGreet is a recommended app
  for the login screen, not a separate login-manager prompt). Selection happens
  before dependency steps and determines apt/build dependencies for the Debian
  packages step and whether ReGreet's source is downloaded/configured. ReGreet
  configures greetd only when selected; otherwise leave the existing login
  manager untouched. No separate login-manager selection step or
  `--login-manager` option.
- **Browser integration:** ask only when a Firefox-family browser needs it;
  prompt concisely (`Integrate Firefox ESR?`). Selected Firefox ESR takes
  precedence even if not yet installed; otherwise the preferred browser
  (`Apps.get("browser")`) is classified by desktop id, recognizing Firefox
  ESR/Firefox, Iceweasel/IceCat, LibreWolf, Waterfox, Floorp, Zen and Mullvad
  Browser. `signal.firefox` syncs userChrome prefs, the media-bridge extension
  and native-messaging host into `~/.mozilla/{firefox,firefox-esr,iceweasel,icecat}`
  and the variant profile roots; Chromium/Chrome/Brave/Vivaldi/Opera/Edge use
  native MPRIS/Media Session + system theming, are treated as already
  integrated and are never prompted or shown an installer button. If the
  preferred Firefox-family browser has profiles but missing integration, the
  volume/media dropdown's empty media section shows the `Now Playing` heading
  and a one-click `Install <browser> integration` button that runs
  `firefox.sync` and records the choice as enabled. Never render a "Nothing
  playing" placeholder: when nothing is playing and integration is already
  installed, omit the media heading/section entirely; when media is playing,
  show the heading and track and never the integration button. The
  native-messaging host name is `signal_de.media_bridge` (underscore, no
  hyphen); Firefox `connectNative` rejects hyphens in the application name, so
  sync/remove also clean up the obsolete `signal-de.media_bridge.json`
  manifest.
- **Debian packages:** do not list already-installed/unchanged packages in dry
  runs or summaries; report only packages installed/refreshed/built. The
  installer owns apt dependencies through a local `signal-de` metapackage
  generated by `lib/signal/meta_package.lua`: newly pulled-in packages are
  marked automatic and can be cleaned with `apt remove signal-de && apt
  autoremove`; manually installed user packages keep their manual flag. Keep
  `U.pkg_installed()` multi-arch safe and append command output to step logs
  with line-buffered stdout so summaries stay last.
- **Build memory/speed:** `U.cargo_jobs(profile)` chooses jobs from available
  memory and per-build profiles; `CARGO_BUILD_JOBS` overrides all. Profiles:
  Flectar `{per_job_gb=8, max=2}` with thin LTO off; Niri `{4, 2}`; Alacritty
  `{3, 3}`; Manuscript/ReGreet/xwayland-satellite/Starship `{2, 4}`.
  Keep pinned source trees intact when already at the target tag and patch
  applied so Cargo reuses cached objects; source builds record the patch SHA
  in `.signal-de-patch.sha256` so changed patches force a rebuild. The
  progress crate count is actual `Compiling` lines (cached crates skipped), not
  total graph crates.
- **Fonts:** pinned Source Sans Pro (interface) and Source Code Pro Nerd Font
  Mono (terminal) bundles install to `~/.local/share/fonts/` and refresh
  Fontconfig; defaults are `font=Source Sans Pro`,
  `mono_font=SauceCodePro Nerd Font Mono`.
- **Recommended app defaults:** `recommended_apps.lua` lists ReGreet, Firefox
  ESR, Nautilus, GNOME Text Editor, GNOME Calculator, Manuscript, Flectar Mail,
  Loupe, Showtime, Amberol, and Starship. GNOME Text Editor is the plain-text
  editor; Manuscript is the Markdown editor; GNOME Calculator is the utility
  calculator. Recommended apps stay GTK4/libadwaita-first; avoid
  non-GTK toolkits such as Meridian. Removed recommended app ids map to their
  GTK4 replacement when reading an old selection (`chord` →
  `gnome-text-editor`), and `legacy.lua` removes the old installed artifacts and
  stale MIME default on install/update. Selected apps become XDG defaults; apt
  picks refresh from Debian repos; Rust source/cargo builds stay updatable.
  Unchanged patch/source builds are reused. Showtime launches through
  `~/.local/bin/showtime` → `signal-de-showtime` with the GTK4 resize shim
  (`config/showtime/no-resize.c`) preloaded, blocking fit-to-video
  default-size changes (including initial file-open launches) so video loading
  keeps the Niri layout size, and a user Showtime desktop override routes
  `Exec=showtime` through the launcher. Do not add a compositor-side
  `ignore-client-resize` rule: Niri rejects unknown rule keywords and drops the
  whole config (falling back to unthemed defaults), so managed Niri config must
  stay valid (`niri-sde validate`).
- **Updating pinned sources and recommended apps:** When bumping a dependency
  or recommended app, remove obsolete version-pinned patch files and update
  every recipe/config reference in the same change; do not accumulate old
  patch files. Re-check every integration that customizes a component:
  feature registrations, templates/outputs, config seeders, patches, desktop
  IDs/MIME defaults, build dependencies, and manifest artifacts. If a
  component changes its config path/format or is replaced, update or remove the
  corresponding adapter, old-id mapping, and cleanup so customization does not
  silently break. Seeders must preserve existing user configs and tolerate
  schema changes; add fixture/operational coverage for generated outputs and
  seeding behavior.

## Theme and desktop rules

- **Theme source of truth:** `~/.config/signal-de/theme.conf` (defaults in
  `theme/theme.conf.default`). `theme_mode=auto|manual`; `appearance=auto|dark|light`;
  `palette_variant=default|inverted|complementary` (legacy `complimentary`).
  Colors, ANSI palette, fonts, spacing, padding, corner radius, shadows,
  opacity, focus, overlay, clock/date, login wallpaper, idle lock/display/suspend
  timeouts, dim brightness, screen-off fade, notification preferences
  (`notifications_calendar`, `notifications_calendar_lead`,
  `notifications_battery`, `notifications_battery_threshold`,
  `notifications_battery_full`, `notifications_filesystem`,
  `notifications_filesystem_threshold`,
  `notifications_filesystem_inode_threshold`, `notifications_memory`,
  `notifications_memory_threshold`, `notifications_thermal`,
  `notifications_thermal_threshold`, `notifications_updates`,
  `notifications_reboot`, `notifications_build`), and display outputs live
  here. Auto appearance resolves
  to concrete dark/light; generated CSS/backgrounds never hardcode appearance.
- **Two fonts only:** Source Sans Pro (interface) and SauceCodePro Nerd Font
  Mono (terminal), sizes in points. Use theme values; do not hardcode fonts.
- **Layout scale:** `corner_radius`, `spacing`, `padding` drive geometry.
  Panels/cards use `2× padding`; controls/rows/inputs use `1.5× padding`
  horizontally and half vertically; gaps/dividers use `spacing`; tight metadata
  lines use `round(spacing/4)`.
- **Custom panels:** use `uikit.lua` (surfaces, metrics, rounded geometry,
  Pango, scrolling, dividers, row highlights, buttons, `toggle_size`/
  `draw_toggle`, and `draw_option_entry` for option rows), `icons.lua`, and
  `ui.lua` (single-instance exclusivity). Draw with Cairo/Pango, not GTK theme
  widgets. Reuse and extend the shared UIKit components before hand-rolling
  toggle switches or list/option rows in a dropdown.
- **Waybar:** generated core at `~/.config/waybar/signal-de/{config.jsonc,style.css}`;
  user `config.jsonc` includes the core and user `style.css` imports it so local
  overrides win. CSS reloads in place, tooltips use descriptions, empty tray is
  zero-width without GTK `:empty`. Tray sits between launcher and window title;
  tooltips anchor bottom-center via `config/waybar/center-tooltip.c`
  (`SIGNAL_TOOLTIP_DELAY_MS`, default 3000). The rocket Quick settings icon
  sits next to the settings gear using the same icon rise/sizing and module
  padding/margins; it opens `signal-de-quick`. The `custom/window` search module
  always shows a clickable Material search glyph (switching to a pointer glyph
  before the focused title/app id when present); it emits Pango markup with
  `escape=false` and truncates long labels in the script. `signal-de-background-tray`
  tracks user GUI processes with no open Niri window, skips apps that already
  expose StatusNotifierItems, and registers temporary `org.kde.StatusNotifierItem`
  objects on their own session-bus connections so Waybar's native tray shows
  their fixed dark/light tray pixmaps (refreshed on appearance change). The
  bridge tracks process instances that have had an open window, so a freshly
  launched app never flashes a tray icon before its first window appears and
  only reappears after its last window closes while that process is still
  running. Clicking activates/relaunches the desktop entry, and right-click
  opens a `com.canonical.dbusmenu` menu whose Quit action terminates the app's
  full process tree (SIGTERM, then SIGKILL if still alive). It uses the session
  bus and does not host GTK.
  The custom battery module is hidden via `--available` when no battery exists
  (desktops); on laptops it shows the percentage like volume, uses the
  lightning-bolt icon while charging, and puts the charge/remaining estimate in
  its tooltip. Clicking opens `signal-de-battery` with per-battery status rows
  (multi-battery laptops).
- **GTK/Firefox:** GTK3 uses generated `Signal-Dark`/`Signal-Light` themes
  (`config/gtk/gtk-3.0/gtk.css.tmpl`); GTK4/libadwaita follows
  color-scheme/accent via gsettings/portal; Firefox chrome uses generated
  `~/.config/signal-de/firefox/userChrome.css`. GTK interface/document/mono
  font names come from `theme.conf` at point sizes; gsettings
  `text-scaling-factor` is kept at `1.0` because Niri scales outputs itself.
  GTK file choosers (including the portal backend used by GTK4 apps) and
  Nautilus get `sort-directories-first=true` from the theme sync.
- **Icon theme aliases:** missing app icon names must resolve inside the Signal
  icon theme instead of falling back to hicolor/Adwaita. Curated aliases live
  in `icon_theme_build.lua`; semantic aliases for installed desktop entries are
  derived from the parsed launcher app cache (`apps-entries.cache`) into a
  separate `icon-aliases.json` cache (`icon_aliases.lua`) whenever that cache is
  built (install/update/startup prewarm). Dynamic palette icon caches store only
  recoloured icons; aliases are layered onto the installed theme and its marker
  includes the alias signature, so app changes refresh aliases without
  regenerating recoloured SVGs. Fixed monochrome tray themes
  (`Signal-Tray-Dark` with light glyphs on dark appearance and
  `Signal-Tray-Light` with dark glyphs on light appearance) are generated once
  from every base icon as heavier-stroke single-color SVGs and packaged with
  the base bundle; they are never recolored per wallpaper palette.
  `tray_icons.lua` resolves background-app tray icons against the active
  appearance with semantic-alias and generic executable fallbacks. Bump the
  icon-theme version and repackage the bundle when changing the base set or
  tray variants.
- **App defaults:** `app_defaults.lua` is Signal's per-app config adapter
  pattern: seed missing first-run typography/palette/layout values without
  touching existing user files. When adding, replacing, or upgrading an app,
  update or remove its adapter or template output and verify it still matches
  the current config schema (seed only missing configs; never clobber user
  edits).
- **Contrast guarantees:** Auto palettes and generated Manuscript roles repair
  text/syntax colours to at least 4.5:1 against `bg`, `surface`, `surface_alt`,
  code/table/inline-code and callout backgrounds, search highlights and accent
  fills (`accent_fg` always readable on accent, including after manual accent
  edits and after role repair); generated theme files write atomically so
  file-watchers reload complete content instead of truncated files.
- **Generated app themes:** Theme files for installed apps (for example Flectar
  Mail and Manuscript) are generated outputs, not hand-edited settings. Keep
  templates under `config/<app>/`, register outputs in `features.lua`, and add
  every template/output to `theme.lua`'s `OUTPUT_PATHS`, `TEMPLATE_SOURCES`,
  `CACHE_TARGETS`, and cache hash so wallpaper changes warm and reuse them.
  Generate both light and dark palettes where the app can switch live; patched
  apps watch the generated file and reload without rewriting user settings.
  Manuscript's patched watcher monitors the config directory for atomic
  replacement, forces libadwaita's color scheme from the generated `mode`, and
  refreshes markdown/sourceview/theme tags live; SourceView scheme XML files
  must be written before the watched palette file so rescans see complete
  output. Manuscript role contrast is repaired against normal surfaces,
  code/table/inline-code backgrounds, callouts, and accent fills. Declare
  managed outputs in `config_layout.lua` so uninstall cleans them up.
- **Shell prompt and shell integration:** `config/starship/starship.toml.tmpl`
  + `shell_prompt.lua` provide `one-line-light` (default), `one-line-heavy`,
  `two-line-light`, and `two-line-heavy` Signal DE prompt presets. Light
  prompts stay minimal and never use background colours; heavy prompts add
  user@host, duration, and an inverted accent directory pill. Formats include
  Git, Mercurial, Fossil, and Pijul VCS modules, keep to two or three palette
  tones, use ANSI-indexed palette colors (never truecolor hex) so already-drawn
  prompt lines recolor when the terminal's ANSI palette changes live, and use
  correct `\n` escapes/read-only styling. Apps emitting truecolor RGB cannot be
  retroactively recolored by the terminal; indexed ANSI output follows the
  terminal palette. Rendered Starship
  config goes to `$STARSHIP_CONFIG` when set, otherwise
  `$XDG_CONFIG_HOME/starship.toml`; an unmanaged/custom `starship.toml` is
  preserved and shown as **Custom** until a preset is selected. Shell
  integration itself is generated at package/install time from one shared
  user-path list in `shell_prompt.lua` (`~/.local/bin`, then `~/.cargo/bin`)
  and shipped as `/usr/share/signal-de/shell/signal-de.sh` (sourced by an
  existence-guarded fence in existing bash/zsh rc files) and
  `/usr/share/fish/vendor_conf.d/signal-de.fish` (fish `.d`, no config.fish
  edit). The same list renders `~/.config/environment.d/20-signal-de-path.conf`
  during session install/update so systemd user services and desktop launches
  get the same PATH as shells (theme render never writes session environment
  files). Never write aliases/prompt code into user files. Settings → Theme →
  Prompt uses clickable Cairo preview tiles (no separate style dropdown).
  Starship itself is a pinned source package (`v1.28.1`) built with Cargo into
  `~/.cache/signal-de/starship-target` and installed as
  `~/.local/bin/starship-sde`; shell integration invokes that path directly so
  any other system-wide Starship installation is left separate. Cargo is only
  used as a build tool for source packages, never as an install manager.
- **Login/lock:** `login_bg.lua` resolves the desktop (or dedicated login)
  wallpaper and copies the raw file world-readable under
  `~/.signal-de-login-bg/` so the `_greetd` greeter and the user lock screen
  share one image (both scale it at runtime). The frosted-glass disc is a
  translucent 75% appearance-matched scrim drawn as a CSS element by both
  themes (`.glass-disc` on gtklock, `frame.login-center` on ReGreet), sized to
  half the output height (logical px; static CSS uses the same formula, and
  patched ReGreet/gtklock re-derive it at runtime on monitor/geometry changes)
  with a clock of `0.12×` and date of `0.28×` the disc, so the clock/date/form
  always fit with ≈4-5× the theme spacing of padding, and login/lock stay
  pixel-identical at any resolution; ReGreet patches are
  `patches/regreet-0.5.0-signal-login.patch` and
  `patches/regreet-0.5.0-signal-geometry.patch`; gtklock uses generated
  `~/.config/gtklock/{layout.ui,style.css}` plus
  `patches/gtklock-4.0.0-signal-geometry.patch`. Both share row metrics, fonts,
  placeholders, clock/date, background, and the clock/date type scale (4px date
  gap, 40px clock-to-form gap); the lock body must contain the same visible
  rows as the login form (keep the caps-lock/error labels on the unlock-button
  row so empty labels add no height, or the centered clock shifts relative to
  login). `/etc/greetd/niri.kdl` points at the `_greetd`-writable
  `/var/lib/regreet/greeter.niri.kdl` that `signal-de-greeter-apply` rewrites
  (atomically, only when content changes so Niri's file watcher does not reload
  outputs mid-startup) from the selected user's display config
  (`display.render_blocks`, including per-output scale/mode), seeded from the
  user's staged Niri config or the default bundle on first install. ReGreet's
  dynamic geometry ignores invalid or transient 0x0 monitors and never emits
  zero-size CSS overrides. Greeter compositor stdout/stderr (including
  the startup-script ReGreet invocation) is redirected to
  `/var/log/regreet/greeter.log` rather than the greeter VT. `signal-de-lock`
  prepares the login wallpaper and avatar before launching its fade or
  `gtklock`, and refuses to start `gtklock` if that image is unavailable;
  explicit lock/logout and reboot/shutdown (shared by the power menu and
  launcher through `signal.power_action`) use the uniform compositor fade
  (500ms via `ui::fade::FADE_DURATION`), while `lock_fade_ms` (default 2s) only
  controls the interruptable idle fades (idle auto lock, screen off, idle
  suspend);
  login and unlock fade in from black. Lock/login themes derive their own
  palette from the effective lock/login wallpaper (custom `login_wallpaper`
  when `login_use_desktop=0`, otherwise the desktop wallpaper): a matching
  desktop wallpaper reuses the desktop palette exactly; a different custom lock
  wallpaper uses its cached auto palette (same `appearance`/`palette_variant`)
  for `gtklock`, ReGreet CSS/TOML, and login-background compositing, leaving
  the desktop palette untouched. `signal-de-idle` drives `swayidle` with
  independently sorted lock, dim, screen-off, and suspend timers plus
  `before-sleep` lock only when `lock_before_suspend=on`; defaults are lock
  5m, screen off 10m, dim off. `signal-de-screen` dims the backlight to
  `dim_brightness` (restoring it on activity) and fades to black before turning
  monitors off, canceling on activity and restoring brightness/clearing
  fade/monitor state via `--restore`. Quick settings overrides are session-only
  (stored under `$XDG_RUNTIME_DIR/signal-de`, reset on logout/reboot): Keep
  awake omits all idle timeout events, Airplane mode disables/restores Wi-Fi
  and Bluetooth, Do not disturb toggles Mako's mode, and Touchpad (shown only
  when a touchpad is detected) writes a runtime Niri include symlink
  (`signal-de/quick.kdl` → `$XDG_RUNTIME_DIR/signal-de/niri-touchpad.kdl`) with
  `touchpad { off }` and reloads Niri. Quick settings are for temporary/global
  overrides (not mirrors of individual settings); manually changing an idle
  timer clears Keep awake, and manually toggling Wi-Fi or Bluetooth clears
  Airplane mode.
- **Niri patch:** `patches/niri-26.04-opacity-fade.patch` carries fade actions,
  overview/backdrop pieces, close chips, themed hotkey overlay/helper, window
  focus rules, and lock/logout fade overlay with cancelable idle warning. It
  also provides the two compositor-owned full-screen masks: fade-to-black
  (`ThemeFade`) and the central blur/mask overlay (`BlurMask`, ~500ms ease
  fade, desktop blur from `blur` config plus a 75% appearance-matched scrim).
  Power menu, wallpaper selector and the Super-hold helper all trigger the same
  blur-mask overlay (`signal-blur-mask-in` / `signal-blur-mask-out`; the helper
  does so internally) and draw their own surfaces above it; layers in the
  `signal-de-power` / `signal-de-wallpapers` namespaces multiply their alpha by
  the mask's own clock so panels and mask fade together; their mask-in action
  is deferred until the panel's first frame is painted/committed so the fade
  always begins with content ready. The Super-hold helper is pushed before the
  pointer and every other compositor element so it stays above Waybar
  dropdowns, layer-shell overlays, fades, lock surfaces and the screenshot UI
  at all times. While visible the mask blocks
  pointer/keyboard focus to windows and layers beneath it. Theme
  fade-ins hold every output black until all outputs have presented a frame,
  then reveal together from one timestamp. Locked sessions always focus the
  primary lock surface and confine the pointer there; the greeter compositor
  runs with `SIGNAL_DE_GREETER=1` to confine the pointer to the login screen.
  Update the patch and rebuild; never hand-edit installed binaries.
- **Live reload and wallpapers:** `signal-de-reload` renders/validates configs,
  crossfades Waybar CSS in place, reloads Mako, notifies terminals/browser/
  media, and uses Niri full-desktop snapshot fades for theme/wallpaper changes.
  Added/installed wallpapers are always copied into the hidden library as
  content-hashed files (`<sha1>.<ext>`) and tracked explicitly in
  `wallpapers.list`; derived caches reuse the same content hash plus variant
  names. The Super+W selector has floating Desktop/Lockscreen tabs above the
  stack (separated by twice the theme spacing), with separate remembered card
  positions for each tab. The `-`/random/`+` controls stay below the stack; on
  Lockscreen a `Use Desktop` switch sits
  underneath and controls `login_use_desktop`, using the shared label-left
  Cairo toggle layout. While Use Desktop is on, the lockscreen wallpaper
  scroller fades to 25% opacity (75% transparent, eased fade in/out as the
  switch/tab changes) to show it is disabled and blocks
  focusing/hovering/clicking cards as well as the random button until Use
  Desktop is turned off; normal selector wallpapers stay fully opaque and
  toggling it off fades the scroller back in.
  Lockscreen previews/apply use the lock-only renderer without touching desktop theme
  outputs, GTK settings, or Firefox. `+` opens the grouped cached Wallz gallery, which installs
  multi-selected picks and has a bottom-right `From File` button (to the left
  of `Install selected`, whose label includes `(N)` for the selected count)
  that launches `signal-de-file-picker` and copies the chosen image into the
  library via `WP.add` (never referencing the original external path). The
  library grid opens with keyboard focus: arrows/Home/End move, Space toggles
  selection, Enter installs, and `/` focuses the fuzzy filter (Down from the
  filter enters the grid). The installer is itself a full-screen transparent
  layer-shell overlay in the `signal-de-wallpapers` namespace with a centered
  panel, so it sits above Niri's blur mask and stays focusable when opened from
  the active selector overlay (and owns/releases the shared mask if opened
  directly from Settings). Transparent off-primary click-capturer backdrops
  (`signal-de-wallpapers-backdrop`) match the power menu so clicking the blur
  mask on another monitor closes/confirms the selector. The selector and
  gallery keep the transparent selector/no separators conventions. Settings →
  Appearance begins with a single `Wallpaper` section that explains how the
  wallpaper drives the overall appearance and has one `Select` button that
  launches the full tabbed selector. The legacy non-mutating `--select-only`
  selector mode remains available (`--current PATH --result-file PATH
  --pid-file PATH`) for caller pickers. Lock/login wallpaper changes never
  target desktop wallpaper outputs, GTK gsettings, or Firefox; those follow
  only the desktop wallpaper and auto/light/dark setting. Clicking
  a wallpaper picker/full selector layer surface must not trigger Niri's
  Settings click-outside close rule. First install clones Wallz and
  bootstraps three random picks.
  Wallpaper caches live under `~/.cache/signal-de/wallpapers/<sha>/` (palettes,
  thumbnails, backdrop, login composition, output-size `display-v2-*` JPEGs).
  Background workers prepare wallpapers (PID-locked), selected palette/icon
  variants first, including selector card thumbnails at device resolution plus
  cached `0.9×`/`0.8×` and half-step `0.95×`/`0.85×` neighbor sizes; the
  selector controls apply a selected wallpaper's cached auto palette when the
  debounced preview starts (desktop/lockscreen target, including Use Desktop
  mirroring), with the preparing spinner refreshing to that palette; the
  selector shows up to five cards in a linear, non-wrapping deck with discrete
  position-based sizes (hover steps up one cached size), random die button,
  `600ms` preview debounce, and the target accent on the loading spinner; the
  `-`/dice/`+` controls stay visible during preparation, fade out in sync
  with the start of the 500ms fade-to-black (the preparing spinner appears once
  they finish fading), and fade back in when the reveal fade-in starts; card
  selection, hover, random, remove and arrow navigation are locked from the
  moment preparation starts until the preview finishes.
  The gallery's `From File` and `+` add paths both copy into the library;
  Escape, Enter, outside click, and close keep the selected desktop/lockscreen
  state (no restore of the previous one). Selector previews fade wallpaper/windows while staying visible
  and render in a worker (indicator after 750ms). Reload signals only the
  interactive OpenCode TUI (skip
  `opencode serve --service`, `opencode-pty`, and `run` children), waits
  briefly for Alacritty to reload before `SIGUSR2`, and holds the fade settle.
- **Keyboard/focus:** `Super`+letter launches; `Super+Space` opens the launcher
  directly, `Super+F` opens window search, and `Super` arrows/pages/numbers
  focus windows and switch workspaces on the current monitor; `Super+Shift`
  moves windows/columns/workspaces on that monitor; `Super+Ctrl` resizes and
  lays out windows; `Super+Alt` focuses monitors; `Super+Alt+Shift` moves
  columns to another monitor's active workspace. Escape closes overlays;
  Enter/click activates; file pickers select single-click, open double-click.
  Divider drag/`Super`+right-drag resizes adjacent columns together. Held
  `Super` (2s) opens the shortcut helper, canceled by input; helper fades in
  with the shared blur/mask overlay above all layers and blocks clicks/focus
  beneath it. Helper completions add
  one modifier at a time to the chord string and are order-independent, so
  multi-modifier combinations are revealed from either held prefix.
- **Settings window:** fixed 1024×820 centered overlay (Niri rule + patched
  compositor); clicking outside closes it. Launcher/window search is also
  1024×820 centered. Sidebar order is About, Account, Date & time, Appearance,
  Behavior, Display, Network, Bluetooth, Applications, Notifications.
  Appearance starts with a consolidated Wallpaper section: label-column-width
  cached borderless thumbnails on the left (full-width desktop when Use Desktop
  is on; otherwise a bottom-right lockscreen thumbnail behind a top-left
  desktop thumbnail overlapping 50% horizontally and vertically, making both
  cards larger) and the explanation text plus one `Select` button aligned in
  the control column on the right.
  Thumbnails are prewarmed/cached for both desktop and lockscreen modes and
  refresh when an external selector changes either wallpaper. Below it:
  Colors (Mode/Source/variants plus an Opacity subsection), Fonts, Style,
  window Shadows/Animations, and prompt styles. The Icons selector is gone:
  Signal icons are always generated variants from the active palette.
  Behavior includes window focus model/opened-link focus,
  lockscreen automation (lock timeout and fade), and power display/suspend idle
  controls. Legacy page requests and saved page state map removed sections
  (`theme`/`windows`/`lockscreen`/`screenlocks` to Appearance, `power` to
  Behavior). About includes Updates (default landing page unless a previous
  section/scroll position is remembered, including Waybar's settings button);
  cards keep natural height. Network and Bluetooth device cards expand their
  Edit/Details section inline directly beneath the selected card (selecting
  another collapses the previous one), and Network connections are grouped into
  Internal interfaces, Wireless devices, and Ethernet devices via
  `Network.connection_group`. Decimal controls with fixed precision (opacity,
  shadow opacity) always show padded zeros (for example `0.90`). Pages backed
  by daemon state (Bluetooth, Wi-Fi) refresh while visible and cancel poll
  timers when leaving the page.
  Settings label columns sit on the left (156px, including the Wallpaper
  thumbnails) and controls on the right, separated by twice the theme spacing
  via the shared row components (`m.row_spacing`). All configuration edits
  route through the central descriptor registry and
  `change_setting(id, updates, opts)` in `lib/settings/gui.lua` (with pure
  value/diff helpers in `lib/signal/settings_changes.lua`): descriptors own
  raw keys, immediate vs deferred behavior, apply flags, UI rebuilds, and
  specialized fast renderers (`lock`, `clock`), write `theme.conf` atomically,
  and are tracked against the window's committed snapshot so numeric-equivalent
  reverts, multi-key changes (theme mode, lock wallpaper, accent foreground),
  and re-selects clear pending entries consistently. All Settings edits stay in
  a process-local draft via `T.set_raw_override()` while the window is open;
  `theme.conf` and external readers remain on the last applied configuration.
  Clicking outside or pressing Escape closes Settings and discards every
  pending edit (including previewed avatar/profile/display changes) by dropping
  the draft and restoring, never by applying. Only explicit Apply commits the
  pending draft and applies changes: visual changes coalesce through
  `lib/signal/settings_pending.lua` and apply behind the fade, while settings
  that need no fade run their hooks immediately on Apply. Every dirty setting
  is recorded in the change counter, including hook-only behavior/timing
  settings (`immediate = true` no longer means apply-on-edit or excluded from
  pending). The Settings window keeps its last applied theme/CSS and
  custom-drawn controls (such as toggle switches) until Apply or Reset so
  pending Mode/palette edits do not recolor it prematurely; only Palette
  preview swatches, pending color inputs, and prompt preview use
  `T.load({ preview = true })` (`T.load({ preview = true })` must not write
  `theme.auto.conf`). A footer is always present and shows the distinct count
  of pending changes ("N pending change(s) [esc] cancel"), empty when clean;
  Apply appears to the right of Reset only when pending changes exist, and
  Reset stays right-aligned when Apply is absent; the footer text line has
  single padding above and double padding below. Reset is enabled whenever any
  touched setting differs from the snapshot, restores the draft/baseline and
  any avatar backup without touching committed config. Non-visual settings
  (idle timers, fade timing, dim brightness, lock-before-suspend, notifications,
  browser-focus/open behavior) still require Apply; their hooks then run
  without a fade. Non-settings actions (network/Bluetooth/account CRUD and
  sync buttons, app/MIME defaults buttons, update actions) remain direct
  actions. Account profile updates are written to AccountsService on Apply and
  rerender login identity then.
  The last section and scroll position persist in
  `~/.cache/signal-de/settings-state` and reopen on the next launch unless an
  explicit page/section argument or request overrides them; switching to a
  different section resets scroll to top (remembered scroll is only for
  closing and reopening on that section). Settings pages
  build their UI from the shared GTK components in
  `lib/settings/components.lua` (configured by `lib/settings/gui.lua`): section
  cards and subsection/sub-subsection hierarchy, field/info rows,
  entries/entry rows, option groups/rows, searchable pickers, steppers,
  toggle switches/rows, selectable/action cards, selector cards, toggle cards,
  conditional groups, accordion items, and action button rows. Reuse these
  components (or extend them cleanly) before writing ad-hoc buttons, entries,
  switches, option rows, cards, or conditional blocks in Settings.
  The Waybar/menu
  Settings action passes no page (old `settings about` commands are treated as
  no request) so it restores the remembered section; direct
  `signal-de-settings <page>` still opens that page.

## Components and responsibilities

- **Theme engine:** `theme.lua` renders templates/GTK3 themes, syncs gsettings,
  prepares login backgrounds/avatars, caches wallpaper outputs, and exports
  `~/.config/signal-de/flectar-theme.conf` for Flectar. `autotheme.lua` derives
  palettes/contrast and resolves `appearance=auto` from the wallpaper's median
  HSL lightness (dark below ~0.42) rather than WCAG relative luminance, which
  underweights saturated darks; `datetime.lua` clock/date;
  `wallpaper.lua`/`wallpapers.lua` display/library caches.
- **Session/accounts:** `session.lua` registers desktop file, portal configs
  and drop-ins, command symlinks, `signal-de-idle.service`, GIMP/Firefox/kitty
  links, Waybar tooltip shim, and invokes ReGreet login configuration only when
  the ReGreet recommended app is selected. `login_manager.lua` configures
  ReGreet/greetd only. `firefox.lua`, `online_accounts.lua`, `calendar.lua`,
  `avatar.lua`, `user_account.lua` handle browser/account/calendar flows.
- **Desktop notifications:** `signal-de-notifications --daemon` polls calendar
  event reminders (from synced caches; it spawns `signal-de-calendar --sync`
  periodically without blocking), battery low/full alerts when battery hardware
  exists, local filesystem space and inode usage above configured thresholds,
  sustained high memory usage (`MemAvailable`), sustained high CPU temperature
  when readable sensors exist, Signal updates available (upstream remote
  tracking commits), local checkout divergence from the installed build
  (`build_info.lua` records the installed commit in
  `~/.cache/signal-de/installed-build.json`; compares local HEAD against it
  without checking out working copies, and flags a patched-Niri binary built
  from an older patch), and `/run/reboot-required`. Settings → About shows the
  same combined status as its update status (remote updates available, pull
  blocked by local changes, rebuild needed for local checkout/Niri patch
  drift, local-only rebuild, or logout required) with an actionable detail
  line. Persistent-condition alerts (battery low, disk/inode,
  memory, thermal) repeat after cooldowns while active; build/update/reboot
  notices re-arm per login session; calendar is per occurrence and battery full
  per charge cycle. Dedupe/latch state lives in
  `~/.cache/signal-de/notifications-state.json`.
  Mako's Do Not Disturb mode suppresses **all** notification delivery without
  changing Settings preferences or advancing notification latches; DND remains
  a session-only quick toggle. Settings → Notifications exposes
  toggles/thresholds and hides battery/temperature controls when hardware is
  absent. `notify-send` is the delivery path. Mako's generated config searches
  the active Signal icon theme plus user/system hicolor/Adwaita trees so
  locally installed apps (e.g. Telegram) resolve without being dependencies;
  it enables actions/history, groups repeated app/summary notifications, and
  exposes an action picker through Fuzzel on middle-click.
- **Desktop components:** patched Niri, Waybar, `signal-de-overview`
  launcher/search, custom dropdowns (`signal-de-media`, `signal-de-wifi`,
  `signal-de-bluetooth`, `signal-de-power`, `signal-de-quick`,
  `signal-de-battery`, `signal-de-calendar`, `signal-de-logout`),
  `signal-de-wallpapers`, `signal-de-file-picker` (reusable themed
  file/image picker), `signal-de-settings`, `signal-de-icon-themes`, idle
  lock/display/suspend (`signal-de-idle`, `signal-de-screen`,
  `signal-de-suspend`, `signal-de-logout --dry-run`), display config via
  `display.lua`, login/lock via ReGreet/gtklock. All screenshot keys route
  through `signal-de-screenshot` (`Print` screen via grim, `Ctrl+Print` window
  via Niri's screenshot-window action with the transient Niri notification
  replaced, `Alt+Print` area via grim + slurp); each saves, copies to the
  clipboard, and posts a clickable notification whose default `Open` action
  opens the saved image with the configured image-viewer role (falling back to
  `xdg-open`/`gio`). Dropdown CLIs prefetch backend
  snapshots (nmcli, bluetoothctl, pactl/playerctl, cached calendar data) before
  loading the lua-lgi/GTK GUI so queries overlap GTK import and the first frame
  is populated; keep the `UIKit.after_present` loading fallback for direct/no-
  prefetch calls and keep new backend probes off the pre-paint path.
- **Audio routing:** session links
  `~/.config/pipewire/pipewire-pulse.conf.d/51-signal-switch-on-connect.conf`
  enabling PipeWire's `module-switch-on-connect`, and
  `~/.config/wireplumber/wireplumber.conf.d/51-signal-bluetooth.conf` setting
  `session.suspend-timeout-seconds=0` on `bluez_output.*` so idle headsets keep
  their A2DP transport. `volume_daemon.lua` also detects newly appearing
  `bluez_output.*` sinks, switches the default sink and moves active streams,
  and applies saved or 100% default volume to new sinks. Keep output selection
  using `audio.lua` (media dropdown) in sync. `signal-de-bluetooth --daemon`
  (started from `config/niri/autostart.kdl`) reconnects the last-used Bluetooth
  audio device; `signal-de-bluetooth --connect <addr>` retries BlueZ
  `InProgress`/busy connections by clearing stale state with `disconnect`.
  `bluetooth_autoconnect.lua` clears stale WirePlumber `bluez_output.*` sinks
  before reconnecting, verifies audio readiness, and resets a connected device
  whose sink stays missing. `volume_daemon.lua` primes Bluetooth sinks and sends
  a silent keepalive pulse every 20s so idle headsets stay connected. Waybar's
  custom Bluetooth module (`signal-de-waybar-bluetooth`) shows the connected
  alias for one device and `N Devices` with a per-device battery tooltip for
  multiple devices. Match `pactl` cards to sinks via `object.id`/`device.id`,
  never card `index`, or card fallbacks duplicate the real outputs.
- **Launcher scopes:** `signal-de-overview` accepts `--scope all|windows|files|actions|apps`;
  each scope shows a placeholder matching only what it searches (for example
  `Search windows…`). Window search contains only open windows and never mixes
  in window actions; when a scope has only one search section the section
  header is omitted. File search indexes both files and folders.
- **Application defaults:** `apps.lua` discovers `.desktop` entries, maps roles
  (`terminal`, `browser`, `files`, `editor`, `markdown`, `mail`, `calendar`,
  `contacts`, `images`, `video`, `music`), reads/writes `mimeapps.list` and
  `apps.conf`, reports missing roles; the launcher must not call
  `Apps.refresh()` on every open (the entries cache is validated on load and
  refreshed by install/prewarm). `app_defaults.lua` seeds a fresh
  Manuscript config with the interface font/size while preserving existing
  configs.
- **Central installation manifest:** `installed.lua` stores
  `~/.config/signal-de/installed.json` with each source/core/recommended
  component's owned files, cache directories, desktop IDs, package/source and
  version metadata. Source recipes record via `Installed.record`/`record_app`;
  `session.install` runs `Installed.reconcile`, which removes artifacts of
  components no longer selected/cataloged and repairs stale MIME defaults.
  APT packages stay owned by the `signal-de` metapackage: changing Depends
  drops old app dependencies and the normal `apt remove signal-de &&
  apt autoremove` path cleans them. `legacy.lua` is only for pre-manifest/root
  one-time migrations; do not add new per-app migrations there.
- **Online accounts and Flectar:** GNOME Online Accounts + EDS are the
  account/calendar backend. Flectar Mail is pinned at `v0.1.0-beta.2` with
  `patches/flectar-v0.1.0-beta.2-goa-bridge.patch`. The patch mirrors GOA
  accounts and calendar/contact services on launch and `flectar-mail goa-sync`,
  fetches live OAuth access tokens/passwords over session D-Bus in memory only
  (never stored in Flectar DB/keyring/logs; refresh tokens stay with GOA),
  shows GOA-managed badges in Settings, launches Calendar/Contacts panes via
  `--calendar`/`--contacts` and `.ics`/`.vcf` suffixes with separate desktop
  entries, and applies Signal's palette, appearance, rounding, spacing, and
  padding from `~/.config/signal-de/flectar-theme.conf` while following
  updates. GOA-linked Google mail uses IMAP/SMTP XOAUTH2 with the GOA token
  (`https://mail.google.com/` scope) because GNOME's OAuth project does not
  enable the Gmail REST API; Google calendar/contacts use GOA token CalDAV and
  CardDAV. The patched startup mirrors GOA metadata into Flectar automatically
  on launch; there is no manual sync button in Settings. External
  mail/authorization links launch through
  `signal-de-open-url` (allow-listed `http`, `https`, `mailto`, `tel`), which
  opens the URL with the Niri activation token and focuses the browser window
  for web links according to Windows → Opened links
  (`focus_browser_on_open=on|off`, default `on`). `git` is required.
- **Updates:** `signal-de-update` / Settings → About checks the git remote
  (cached 6h, prewarmed), pulls `--ff-only`, re-runs the idempotent installer
  in update mode, rebuilds changed deps/recommended apps, and reports logout
  needs (Niri/ReGreet binaries changed). Update mode runs `signal.cleanup` to
  prune orphaned wallpaper cache hashes, theme caches/temp files, dynamic icon
  theme cache signatures, login backgrounds, avatar/Wallz/picker caches, dead
  worker pid files, missing wallpaper manifest entries, and generated outputs
  for unavailable optional apps. If there is no git checkout, remote,
  upstream branch, or fetch fails—including an empty/unborn remote with no
  refs yet—Update falls back to reinstalling from the local checkout instead of
  failing. When the remote has `main`/`master`/HEAD but no configured upstream,
  Update detects that branch automatically. Dirty local changes block pulling a
  remote update, but do not block the local-source fallback reinstall. Settings
  → About → Update Signal shows an inline sudo password row (matching
  cards/entries/buttons) and passes the password via `Sudo`/
  `signal-de-sudo-askpass` so apt/build/session steps reuse it. Updates run
  detached and publish `update-state.json` plus the installer's
  `install-progress.json` (step status/details) so Settings shows live steps and
  keeps the state if the window closes; `update.log` is written by `update.lua`,
  and a dead updater PID is reconciled to an error state.
- **Existing-install updates:** `./signal install` auto-detects an existing setup
  (`installed.json`, `install-choices.json`, `recommended-apps.json`, or
  `theme.conf`) and rebuilds the current working copy with saved app/browser
  choices, prompting only for newly introduced recommended apps once and
  reusing satisfied components; it does **not** pull git. `./signal update`
  fast-forwards the working copy from its upstream tracking branch when needed
  (refusing dirty divergent pulls, or falling back to rebuilding locally when
  no remote/tracking branch exists) before rebuilding. `signal-de-update` and
  Settings → About → Update pull through the same path and invoke
  `./signal update`. `./signal remove` runs the uninstaller; `./signal purge`
  also removes user settings and configs.
- **Saved install choices:** recommended-app selections persist in
  `~/.config/signal-de/recommended-apps.json`; `install_choices.lua` stores
  `~/.config/signal-de/install-choices.json` with seen app ids and the Firefox
  browser-integration choice. Updates reuse existing choices without prompting;
  newly introduced recommended apps prompt once (terminal installer shows only
  new rows, Settings GUI shows inline checkboxes in the Updates card, and
  declined ids are marked seen). Browser integration is asked once if unset.
  Theme has Starship prompt styles managing `~/.config/starship.toml` and shell
  rc blocks.

## Upgrade and removal prompts

When asked to update, refresh, replace, or remove a dependency, pinned source,
or recommended app, use these abstract checks as prompts rather than relying on
component-specific notes:

- Check upstream for newer releases/tags and review changes that affect
  integration: config paths/keys/formats, CLI flags, desktop IDs, hooks,
  dependencies, and build requirements. Bump pinned versions, recipe URLs/
  archives, checksums, and version markers together.
- Audit patches: confirm each still applies to the new target and still
  provides the required behavior. Replace version-pinned patch files and all
  recipe references, remove obsolete patches for earlier versions, and verify
  pristine-target apply, reverse-dry-run, build, and feature checks.
- Audit every customization and hook: templates/outputs, generated configs,
  config writers/seeders, feature registrations, desktop IDs, MIME defaults,
  wrappers/symlinks, build dependencies, and manifest artifacts. Confirm
  generated output matches the updated component's behavior and still preserves
  existing user files/edits.
- When a dependency, package, patch, or recommended app is removed or replaced:
  delete its obsolete patches, templates, seeders, feature handlers, and stale
  installed artifacts; map old selection ids to the replacement; clean up MIME
  defaults and manifest entries; keep user data/settings; and update docs/tests.
- Validate in an isolated `HOME`/`XDG_*` tree with the relevant safe test/dry-run
  suites before relying on a live update.

## Testing

- `bin/signal-de-test` runs fast, dependency-free fixture/parser/update/behavior
  tests. `--ui` runs isolated headless Settings page smoke tests, `--operational`
  runs isolated theme rendering and installer fresh/existing dry-runs, and
  `--all` runs every safe suite. External command parsers are fixture-tested so
  tool output changes fail loudly; use `LC_ALL=C` and structured/JSON output when
  available.
- Behavioral/path tests exercise side-effectful commands with isolated
  `HOME`/`XDG_*`, dry-run modes, temporary git repos, and stub binaries/installers:
  update apply/fallback/dirty guards (`Update.apply` accepts `root`,
  `install_cmd`, and `notify` options), lock/suspend/idle dry-run and print
  paths, lock launch with a stub `gtklock`, and logout `--dry-run`/stub Niri
  quit. Cover new side-effectful paths this way instead of skipping them; never
  run a real update, logout, lock, or suspend in tests.
- UI smoke tests use `--smoke-headless` plus a temporary `HOME`/`XDG_*` tree
  (including `XDG_RUNTIME_DIR`) and unique `SIGNAL_SETTINGS_APP_ID`; they must
  not touch the live window, live config, sudo passfiles, or session state. If a
  test really must exercise a live setting, snapshot it first and restore it in
  all paths. `Sudo.cleanup()` removes only passfiles created by the current
  process unless given an explicit path (the update process owns the
  Settings-created passfile).
- Operational tests must avoid destructive or session-ending actions: no
  logout, lock, suspend/reboot/shutdown, network toggles, or real updates;
  prefer dry runs and isolated temporary environments.
- Whenever the user asks to fix a bug, add an abstract regression test for the
  failure class (not just the exact fixture) so it cannot silently recur. Choose
  the lightest fitting layer: pure/parser test, headless UI smoke test, or
  behavioral path test with isolated `HOME`/`XDG_*` and stubbed side-effectful
  commands. Confirm the test would catch the old behavior; if a bug cannot be
  tested safely, document why and cover the nearest pure/decision path instead.
  Add regression tests alongside other behavior changes too, instead of relying
  only on manual checks. The suites are on-demand: run them when touching
  parsers/UI/installer behavior, before tagging a release, or when explicitly
  requested—not after every routine edit or update.

## Verification checklist

- `luac5.4 -p` (and `luac5.3 -p` for GTK/lua-lgi files) changed Lua.
- On demand or before tagging a release, run `bin/signal-de-test --all`.
- Theme render/reload writes only XDG paths; repository stays clean
  (`git status --short`). Smoke-test fresh `HOME`/`XDG_*` defaults.
- Validate generated configs: `niri validate`, GTK CSS parsing, `xmllint` XML.
- Settings smoke tests use a unique `SIGNAL_SETTINGS_APP_ID` so the live window
  is untouched.
- Lock/idle changes: dry runs (`signal-de-lock --dry-run`, `signal-de-idle --print`,
  `signal-de-suspend --dry-run`) instead of live actions.
- Installer changes: test dry-run in an isolated `HOME`/`XDG_*` tree; verify
  line widths ≤100, spacing conventions, question order, and selected-app
  dependency propagation.
- Icon theme changes: bump the icon-theme version, restyle/rebuild the base
  themes, repackage the bundle, and verify stroke-based icons are not thinner
  than filled icons after sharpening.
- Patched source changes: verify patches apply cleanly to the pristine pinned
  target, reverse-dry-run against the patched source, and pass the relevant
  build/tests plus any feature-specific invariants.
- Dependency/recommended-app upgrades: verify only current-version patch files
  remain, update recipe/template/seeder/feature references, and test generated
  app configs/seeding in an isolated `HOME`/`XDG_*` tree without overwriting
  existing user config.
- Keep changes focused, modular, and documented here when conventions change.
