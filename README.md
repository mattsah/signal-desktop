# Signal Desktop

**A wallpaper-driven, keyboard-first desktop for Debian stable.**

Signal Desktop turns a fresh Debian install into one cohesive desktop. Your wallpaper sets the palette for every surface — the Waybar panel and its dropdowns, notifications, apps, terminal, login and lock screens — and the keyboard takes you anywhere without hunting through menus.

Inspired by the clarity of [GNOME](https://www.gnome.org/), the courage of [Omarchy](https://omarchy.org/), the atmosphere of [Digitaria](https://play.northernwindsaga.com#digitaria), and the long-night focus of [Moebius FM](https://www.youtube.com/@moebiusfm) and [Neoncore FM](https://www.youtube.com/@NeoncoreFM).

## How to install, update, or remove

Clone Signal somewhere convenient (for example `~/Signal`) and use `./signal` from the checkout:

```bash
git clone https://github.com/mattsah/signal-desktop.git ~/Signal
cd ~/Signal
```

### Install

```bash
./signal install --dry-run   # preview the plan
./signal install             # install Signal Desktop
```

### Update

```bash
./signal update --dry-run    # preview the pull and rebuild
./signal update              # pull upstream changes, rebuild, reload
./signal reload              # refresh the live desktop
```

### Remove

```bash
./signal remove --dry-run    # preview the removal
./signal remove              # remove Signal, keep settings/configs
./signal purge               # remove Signal + settings/configs
```
