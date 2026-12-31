# Perch: macOS screenshots

Screenshots collect in a drawer at the edge of the screen, ready to drag, paste or annotate. macOS 26+, no dependencies.

<img src="docs/peek.png" width="32%" alt="Screenshot preview"> <img src="docs/drawer.png" width="32%" alt="Screenshot drawer"> <img src="docs/select.png" width="32%" alt="Two selected screenshots">

- **Peek** — A new screenshot slides out for a few seconds. Drag it into an app, copy it or let it tuck away.
- **Tab** — Hover to open the drawer, click to pin it, Escape to close. Drag the tab to switch sides or displays.
- **Drawer** — Recent screenshots, grouped by time. ⌘-click several to drag or copy them together.
- **Editor** — Double-click a screenshot to add arrows, highlight text or crop. Save writes a new PNG beside the original.

× hides screenshots. “Move to Trash” removes the originals. Crop out secrets instead of pixelating them.

## Install

`./install.sh` builds, installs and launches Perch. [sign.sh](sign.sh) creates a local signing certificate so permissions survive rebuilds.

Turn off competing shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots. Use ⌘⇧4 for an area (Space for a window) or ⌘⇧3 for the screen.

## License

Public domain, under the [Unlicense](LICENSE).
