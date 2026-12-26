# MacVDisplay

A lightweight, zero-dependency macOS command-line tool that creates and manages native GPU-composited virtual displays using CoreGraphics' `CGVirtualDisplay` API — no hardware dummy plug required.

Designed for **headless / clamshell-closed Macs** used for remote automation, screen capture (`screencapture`), VNC / Screen Sharing, and AI agent GUI control without menu-bar bloat.

## Features

- **Native & lightweight**: Single Swift binary (~0% idle CPU, <10 MB RAM), zero third-party dependencies.
- **On-demand or always-on**: Turn the virtual display on/off from the CLI (`vdisplay on` / `vdisplay off`) or configure a `launchd` LaunchAgent (`vdisplay autostart on`).
- **Intel & Apple Silicon**: Works on modern macOS versions that expose `CGVirtualDisplay` in `CoreGraphics.framework`.
- **Configurable**: Custom logical resolution, refresh rate, optional 2x HiDPI backing scale, and display name.
- **Scriptable**: `vdisplay status --json` outputs machine-readable daemon and display state.

## Requirements

- macOS 12+ (tested on Intel MacBook Pro running macOS 26)
- Xcode Command Line Tools (`swiftc`)

## Build & Install

```bash
make build
make install   # installs to /usr/local/bin/vdisplay (override with PREFIX=~/.local)
```

## Usage

```bash
# Start a 1920x1080@60Hz virtual display in the background
vdisplay on

# Start with custom resolution and HiDPI enabled
vdisplay on --width 1920 --height 1080 --refresh 60 --hidpi --name "Headless Display"

# Restart with a new configuration
vdisplay on --width 1440 --height 900 --restart

# Check daemon, lock screen, and macOS display status
vdisplay status
vdisplay status --json

# Wake the display subsystem (useful on clamshell-closed Macs before screencapture)
vdisplay wake

# Stop the virtual display
vdisplay off

# Enable / disable automatic startup on login via LaunchAgent
vdisplay autostart on --width 1920 --height 1080
vdisplay autostart off
```

## Notes for Clamshell-Closed MacBooks

- **Dual-GPU MacBooks**: Keeping a virtual display active may engage the discrete GPU (e.g., AMD Radeon Pro on Intel MacBook Pro). Use on-demand `vdisplay on` / `vdisplay off` when you want minimal idle power and heat.
- **Lock Screen**: `CGVirtualDisplay` runs inside an active logged-in GUI session. Keep the desktop unlocked if you need `screencapture` to capture application windows rather than the lock screen.
- **Autostart Behavior**: Run `make install` before `vdisplay autostart on` so the LaunchAgent points to the installed binary. `vdisplay off` stops the display cleanly without `launchd` respawning it, while unexpected WindowServer terminations exit non-zero so `launchd` automatically recovers the display.
- **Private API**: `CGVirtualDisplay` is an undocumented private CoreGraphics API (the same mechanism used by Sidecar, BetterDisplay, and DeskPad). Future macOS updates may change its behavior.

## License

MIT — see [LICENSE](LICENSE).
