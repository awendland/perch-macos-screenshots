# Perch: macOS screenshots

Screenshots collect in a drawer at the edge of the screen, ready to drag, paste or annotate. macOS 26+, no dependencies.

- **Tab** (bottom edge): all that shows at rest. Hover to pull the drawer out on all screenshots, click to pin it, Escape to close it, drag across the screen to switch sides or displays, right-click for settings.
- **Peek**: a new screenshot slides out for a few seconds. Drag it into an app, copy or annotate it, or let it tuck away.
- **Drawer**: recent screenshots, grouped by when they were taken: bursts within 15 minutes of each other for today and yesterday, then days, then months. Drag one out, or Select several (or ⌘-click) and drag or copy them together.
- **Editor** (pencil or double-click): arrow, line, rectangle, ellipse, text, numbers, highlighter, pen, pixelate, crop. Tools have single-letter keys, colours are 1–8, Shift constrains. Save writes "… (annotated).png" beside the original.
- **Capture**: ⌘⇧4 area (Space for a window), ⌘⇧3 screen. Turn off anything else using those keys, including macOS's own in Keyboard Shortcuts settings. Saves to the macOS screenshot folder.

× only hides things. An original is never edited; only "Move to Trash" touches it. Pixelate is for tidiness: crop out or cover real secrets.

`./install.sh` builds and installs. `./selftest.sh` drives the UI against throwaway folders.

Builds are signed with a self-signed certificate that `sign.sh` creates on first use, so macOS keeps Perch's permissions across rebuilds. It lives in its own keychain in `~/Library/Application Support/Perch Signing`; delete that folder and the next build gets a new identity (and asks for permissions again). Set `PERCH_SIGN_IDENTITY` to use your own certificate instead.

## License

Public domain, under the [Unlicense](LICENSE). Use it however you like.
