# MacVDisplay

[![CI](https://github.com/rinceyuan/MacVDisplay/actions/workflows/ci.yml/badge.svg)](https://github.com/rinceyuan/MacVDisplay/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/rinceyuan/MacVDisplay)](https://github.com/rinceyuan/MacVDisplay/releases)
![Platform](https://img.shields.io/badge/macOS-12%2B%20(Intel%20%7C%20Apple%20Silicon)-blue)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

A lightweight, zero-dependency macOS command-line tool that creates and manages native GPU-composited virtual displays using CoreGraphics' `CGVirtualDisplay` API — no hardware dummy plug required.

Designed for **headless / clamshell-closed Macs** used for remote automation, screen capture (`screencapture`), VNC / Screen Sharing, and AI agent GUI control without menu-bar bloat.

## Features

- **Native & lightweight**: Single Swift binary (~0% idle CPU, <10 MB RAM), zero third-party dependencies.
- **Clamshell-adaptive (`--clamshell-only`)**: Automatically enables the virtual display when your MacBook lid is closed with no external physical monitor attached, and pauses into standby the moment you open the lid or plug in a real display.
- **Built-in resolution matching (`--match-builtin`)**: Automatically matches your Mac's built-in Apple display logical resolution (even while clamshell-closed) so windows keep their exact layout across lid open/close transitions.
- **On-demand or always-on**: Control from the CLI (`vdisplay on` / `off` / `restart` / `logs`) or install a self-recovering `launchd` LaunchAgent (`vdisplay autostart on`).
- **Intel & Apple Silicon**: Universal binary support (`x86_64` + `arm64`) on modern macOS versions exposing `CGVirtualDisplay`.
- **Scriptable**: `vdisplay status --json` outputs machine-readable daemon, lock-screen, clamshell, and display state.

## Requirements

- macOS 12+ (tested on Intel MacBook Pro running macOS 26)
- Xcode Command Line Tools (`swiftc`) to build from source, or download a prebuilt universal binary from [GitHub Releases](https://github.com/rinceyuan/MacVDisplay/releases)

## Install

### Quick Install (Prebuilt Universal Binary — No Xcode Required)

Download the latest universal (`x86_64` + `arm64`) binary from [GitHub Releases](https://github.com/rinceyuan/MacVDisplay/releases):

```bash
curl -fsSL https://github.com/rinceyuan/MacVDisplay/releases/latest/download/MacVDisplay-v0.2.0-macos-universal.tar.gz \
  | tar -xz --strip-components=1 -C /usr/local/bin ./vdisplay
```

*(Replace `v0.2.0` with a newer release tag if available, or download directly from the Releases page.)*

### Build & Test from Source

```bash
make build       # native architecture binary -> build/vdisplay
make universal   # universal x86_64 + arm64 binary -> build/vdisplay-universal
make test        # run automated regression test suite
make install     # install to /usr/local/bin/vdisplay (override with PREFIX=~/.local)
```

## Usage

```bash
# Start a 1920x1080@60Hz virtual display in the background
vdisplay on

# Match your MacBook's built-in logical resolution and only activate when clamshell-closed
vdisplay on --match-builtin --clamshell-only

# Start with custom resolution and 2x HiDPI enabled
vdisplay on --width 1920 --height 1080 --refresh 60 --hidpi --name "Headless Display"

# Restart preserving current settings (or override specific options)
vdisplay restart
vdisplay restart --width 1440 --height 900 --no-hidpi

# Check daemon, lock screen, clamshell, and macOS display status
vdisplay status
vdisplay status --json

# View or follow daemon logs
vdisplay logs -n 50
vdisplay logs -f

# Wake the display subsystem (useful on clamshell-closed Macs before screencapture)
vdisplay wake

# Stop the virtual display
vdisplay off

# Enable / disable automatic startup on login via LaunchAgent
vdisplay autostart on --match-builtin --clamshell-only
vdisplay autostart off
```

## Notes for Clamshell-Closed MacBooks

- **Dual-GPU MacBooks**: Keeping a virtual display active may engage the discrete GPU (e.g., AMD Radeon Pro on Intel MacBook Pro). Use on-demand `vdisplay on` / `vdisplay off` when you want minimal idle power and heat.
- **Lock Screen**: `CGVirtualDisplay` runs inside an active logged-in GUI session. Keep the desktop unlocked if you need `screencapture` to capture application windows rather than the lock screen.
- **Autostart Behavior**: Run `make install` before `vdisplay autostart on` so the LaunchAgent points to the installed binary. `vdisplay off` stops the display cleanly without `launchd` respawning it, while unexpected WindowServer terminations exit non-zero so `launchd` automatically recovers the display.
- **Private API**: `CGVirtualDisplay` is an undocumented private CoreGraphics API (the same mechanism used by Sidecar, BetterDisplay, and DeskPad). Future macOS updates may change its behavior.

## License

MIT — see [LICENSE](LICENSE).
