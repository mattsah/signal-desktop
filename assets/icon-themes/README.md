# Signal icon theme bundle

Packaged copy of the generated **Signal** icon theme (`Signal-Candy-Dark` and
`Signal-Candy-Light`), plus the fixed single-color tray themes
(`Signal-Tray-Dark` for dark desktop appearance with light glyphs and
`Signal-Tray-Light` for light desktop appearance with dark glyphs), derived
from the pinned Candy icon source.

- `signal-icon-theme-<build>.tar.gz` — the packaged base and tray themes.
  `signal-de-icon-themes --install signal` extracts this bundle into
  `~/.local/share/icons` after verifying the SHA-256 sidecar. If the bundle is
  removed, the installer falls back to downloading Candy and rebuilding the
  theme locally.
- `signal-icon-theme-<build>.tar.gz.sha256` — checksum used by the installer.
- `previews/` — contact sheets of the generated icon set and a side-by-side
  comparison with Candy, Papirus and Tela.

Regenerate the bundle and contact-sheet previews after changing the palette or
icon line/folder design:

```sh
bin/signal-de-icon-themes --package
bin/signal-de-icon-themes --previews
```

The builder copies a fresh Candy tree for each build, grades every SVG once
with a uniform muted lightness/saturation band, sharpens line work (thinner
strokes, flat caps, miter joins and squarer corners), replaces the folder family
with custom squarer folders, adds generic app-icon aliases for missing app IDs
(dynamic palette aliases are cached separately from the launcher app cache), and
writes the version marker used by the installer to detect stale installs. The
tray themes are derived once from the finished base themes as single-color,
heavier-stroke SVGs and are not recolored per wallpaper palette.
