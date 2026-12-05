# OmaLink ✨

**Android Continuity, Remote Desktop, Trackpad, OS Control, and AI Agent companion for Omarchy Linux** — featuring a zero-dependency Python bridge, an Omarchy top-bar plugin (`omalink.panel`), live Omarchy theme syncing, silent notification-shade machine vitals + Agy limits, and 5 animated stylized mascots & switchable Android app icons.

> **Website & Docs:** [m30w-m1x.github.io/omalink](https://m30w-m1x.github.io/omalink/) &middot; **Android Privacy Policy:** [m30w-m1x.github.io/omalink/privacy.html](https://m30w-m1x.github.io/omalink/privacy.html) &middot; **Auto-Updates:** Track releases in [Obtainium](https://obtainium.imranr.dev/) (`https://github.com/M30W-M1X/omalink`)
>
> **Latest Android APK (`v3.9.0`):** Download `app-release.apk` and `SHA256SUMS` from [GitHub Release v3.9.0](https://github.com/M30W-M1X/omalink/releases/tag/v3.9.0) and verify with `grep '  app-release.apk$' SHA256SUMS | sha256sum -c -`.

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/00_hero_showcase.gif" width="760" alt="OmaLink animated showcase: Live AI Sessions, Voice & Camera Cast, Arcane Deck, Continuity, and Live Theme Sync" />
</p>

### Omarchy Top-Bar Plugin (`omalink.panel`) & Live AI Agent Sessions

| Omarchy Top-Bar Panel (`CONNECTED DEVICE` Card) | Live AI Agent Sessions (Peek & Reply) |
| :---: | :---: |
| <img src="docs/screenshots/09_topbar_panel.png" width="380" alt="Omarchy Top-Bar Panel with Connected Device card, 10-segment battery gauge, Ring Phone, Send Clip, and Bridge & Pairing footer" /> | <img src="docs/screenshots/10_agent_sessions.png" width="200" alt="Live AI Agent Sessions screen showing open Agy and Claude sessions, tool calls, and NEEDS RESPONSE badges" /> |

### Android Companion App

| Wizard Home & Mascot | Animated Avatars & App Icons | Companion Tools Menu | Omarchy Control Plane |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/01_home_wizard.png" width="200" alt="OmaLink Home screen with Arcane Agy mascot, Sessions badge, labeled quick tiles, AI usage, and spell parameters" /> | <img src="docs/screenshots/08_avatar_picker.png" width="200" alt="Animated Anime Wizard mascot and switchable Android app icon picker" /> | <img src="docs/screenshots/02_tools_menu.png" width="200" alt="Material 3 Companion Tools bottom sheet" /> | <img src="docs/screenshots/04_control_plane.png" width="200" alt="Omarchy Control Plane with vitals, PipeWire audio, Spotify media controls, and output sinks" /> |

| Continuity & Notifications | Wireless Trackpad & Slides | Interactive Terminal | Sanctum & Pairing |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/03_continuity.png" width="200" alt="Omarchy Continuity with phone notification mirror and universal clipboard" /> | <img src="docs/screenshots/05_trackpad_remote.png" width="200" alt="Wireless Trackpad and Presentation Remote" /> | <img src="docs/screenshots/06_terminal.png" width="200" alt="Interactive PTY shell terminal with quick keys" /> | <img src="docs/screenshots/07_sanctum_settings.png" width="200" alt="Sanctum Settings with QR/mDNS pairing, TLS, theme sync, and vitals shade" /> |

---

## Quick Install

### Option 1 — Omarchy Plugin Marketplace

```bash
omarchy plugin add https://github.com/M30W-M1X/omalink.git --enable && \
~/.config/omarchy/plugins/omalink.panel/install.sh --no-plugin --no-restart-shell
```

This adds the **OmaLink** top-bar plugin, verifies all runtime SHA-256 digests, sets up `omalink-bridge.service` with TLS 1.2+, and shows your live pairing QR code right in the top bar!

### Option 2 — Let Your Omarchy AI Agent Install It

Running **Antigravity (`agy`)**, **Claude Code**, **Codex**, **OpenCode**, or **Kimi** inside Omarchy? Paste this prompt into your AI agent:

> Install **OmaLink** from `https://github.com/M30W-M1X/omalink` by following `AGENT_INSTALL.md` in that repo. Clone or update it, run `./install.sh --json`, verify `omalink-bridge.service` and `/api/ping`, validate and enable the `omalink.panel` top-bar plugin, run the bridge unit tests, check optional tools and firewall requirements (ask before running any `sudo` command), and give me the latest Android APK download link plus pairing instructions.

See [AGENT_INSTALL.md](AGENT_INSTALL.md) for the full deterministic AI agent runbook and troubleshooting guide.

### Option 3 — Digest-Verified & Commit-Pinned Release Installer

Download `install.sh` and `SHA256SUMS` for `v3.9.0`, verify the exact `install.sh` artifact against its published SHA-256 digest, inspect it, and run it pinned to the immutable 40-character commit SHA (`1e64df9f32b1b7468ddf91a5ddb4517c2ac4bc3a`):

```bash
curl -fsSLO https://github.com/M30W-M1X/omalink/releases/download/v3.9.0/install.sh && \
curl -fsSLO https://github.com/M30W-M1X/omalink/releases/download/v3.9.0/SHA256SUMS && \
echo "c19a3105a47b326a94b00b9ffed966caa66c4a21c003675544ca0e8b1b4df40d  install.sh" | sha256sum -c - && \
grep '  install.sh$' SHA256SUMS | sha256sum -c - && \
bash install.sh --ref 1e64df9f32b1b7468ddf91a5ddb4517c2ac4bc3a
```

Before starting `omalink-bridge.service`, `install.sh` also verifies the SHA-256 digest of every runtime bridge and plugin file (`manifest.json`, `bridge/*.py`, `omarchy-plugin/*`).

Useful installer flags:
- `./install.sh --ref 1e64df9f32b1b7468ddf91a5ddb4517c2ac4bc3a` — bind remote clone to an immutable 40-char commit SHA (default: `1e64df9f32b1b7468ddf91a5ddb4517c2ac4bc3a`, release `v3.9.0`)
- `./install.sh --json` — machine-readable JSON output (used by AI agents)
- `./install.sh --check --json` — read-only health, service, plugin & tool diagnostics
- `./install.sh --tls` — enable self-signed TLS 1.2+ with SHA-256 pinning (enabled by default)
- `./install.sh --port 7842` — customize listen port (default `7842`)
- `./install.sh --show-pairing` — print the `omalink://pair` URI and terminal QR code locally
- `./install.sh --uninstall` — cleanly remove the systemd user service and top-bar plugin (add `--purge` to delete `~/.config/omalink`)

No Python pip dependencies are required — the bridge runs on **Python 3.11+ standard library only** and secures LAN traffic by default using **TLS 1.2+ with SHA-256 certificate pinning** and a **256-bit cryptographically random bearer token**.

---

## Pairing Your Android Phone

1. Download `app-release.apk` and `SHA256SUMS` from [GitHub Release v3.9.0](https://github.com/M30W-M1X/omalink/releases/tag/v3.9.0) and verify the APK digest before installing:
   ```bash
   curl -fsSLO https://github.com/M30W-M1X/omalink/releases/download/v3.9.0/app-release.apk && \
   curl -fsSLO https://github.com/M30W-M1X/omalink/releases/download/v3.9.0/SHA256SUMS && \
   grep '  app-release.apk$' SHA256SUMS | sha256sum -c -
   ```
2. Click the **OmaLink badge** in your Omarchy top bar — it displays a live **QR code** by default (or run `./install.sh --show-pairing` in a local terminal).
3. Scan the QR code with your phone camera (opens `omalink://pair?...`) **or** open **OmaLink** -> **Sanctum** -> **Scan LAN (mDNS)** / **Paste Pair URI**.
4. If UFW is enabled on your host, scope port `7842/tcp` to your LAN subnet or interface (replace `192.168.1.0/24` with your local subnet):
   ```bash
   sudo ufw allow from 192.168.1.0/24 to any port 7842 proto tcp
   # Or, if using Tailscale:
   sudo ufw allow in on tailscale0 to any port 7842 proto tcp
   ```

---

## Features

- **Live AI Agent Sessions, Mobile `git diff`, & Port Peek**
  - Automatically discovers open and recent desktop **`agy`**, **`claude`**, **`codex`**, and **`opencode`** sessions, shows live tool calls and status (`NEEDS RESPONSE`, `RUNNING`, `OPEN`, `IDLE`), and fires a high-priority Android notification the moment an agent asks a question (`ask_question`) or finishes a build.
  - Review changed files and unified **`git diff`** hunks right inside any session on your phone with **1-tap Commit or File Revert**, and preview running localhost dev servers with **Port Peek** (`/api/system/ports`).
- **AI Agent Remote Controller, Voice/Camera Cast, `@file` Picker & Worktrees**
  - Launch, monitor, stream, cancel, and resume sessions for `agy`, `claude`, `codex`, `kimi`, and `opencode` — with **`@file` fuzzy autocomplete**, **1-tap Isolated Git Worktree** spawning, **Voice-to-Agent ("Whisper Cast")**, and **Camera Snap-to-Agent** (snaps a whiteboard/bug photo straight into the workspace).
  - Live AI usage & quota overview + **5 animated mascots & live switchable Android Home Screen App Icons** (**Arcane Agy**, **Anime Wizard**, **Arcane Cat**, **Cyber-Mage**, **Astral Owl**).
- **Arcane Deck (Landscape Stream Deck Mode) & PipeWire PC-to-Phone Audio**
  - Full-screen landscape **Stream Deck macro pad** live-synced to Omarchy's `colors.toml` with CPU/RAM/GPU gauges, Hyprland workspace tiles, Media/Mic, Screenshot, Nightlight, Port Peek, and **Biometric `hyprlock` Unlock**.
  - **Live Desktop-to-Phone Audio (`/ws/audio`):** Stream 48 kHz stereo PCM audio from your Omarchy desktop (`pw-record`) directly to headphones paired with your Android phone.
- **Omarchy Control Plane, GPU/VRAM & Local LLM (`ollama`) Telemetry**
  - Live vitals (CPU, RAM, **NVIDIA/AMD/Intel GPU utilization & VRAM**, active **Ollama** local models, battery), PipeWire audio/sinks, MPRIS media controls, brightness, Hyprland workspaces, Omarchy toggles, Bluetooth, reminders, screenshots/recordings, and **Biometric Desktop Approval (`omalink-approve`)**.
- **Wayland Remote Desktop, Sidecar 2nd Monitor, Wireless Trackpad & Gyro Air-Mouse**
  - Low-latency Wayland screen stream (`grim`), pan/zoom, virtual mouse pointer (`zwlr_virtual_pointer_manager_v1`), keyboard input (`wtype`), **1-tap Sidecar Mode** (`OMALINK-SIDECAR` virtual headless 2nd Hyprland monitor), and **Gyroscope Air-Mouse / Laser Pointer**.
- **Full Apple-Grade Continuity Suite (Phone ↔ Omarchy)**
  - **Omarchy Top-Bar Connected Device Card:** Real phone name, 10-segment battery gauge, **5G / LTE / Wi-Fi signal bars & Personal Hotspot status**, `● LINKED` badge, **1-tap 2FA / OTP Code Copy**, `Ring Phone`, `Send Clip`, `Open URL` (**Reverse Handoff**), `Mirror` (**macOS Sequoia-style Phone Mirroring**), `Hotspot`, and inline quick-reply.
  - **Drag-and-Drop AirDrop onto Top Bar:** Drag any file or folder (auto-zipped safely without following symlinks) directly onto the OmaLink top-bar icon or `CONNECTED DEVICE` card, or run `omalink-send <path>`.
  - **Full Phone Call Control & Auto-Pause Media:** **Accept** or **Decline** incoming phone calls directly from your Omarchy top bar while automatically pausing/resuming Spotify/MPRIS playback.
  - **Continuity Camera, Sketch Pad & Document Scanner:** Draw with finger or stylus on **Continuity Sketch** or snap a **Document Scan** straight to your Omarchy Wayland PNG clipboard (`Ctrl+V` anywhere), and stream live wireless **Continuity Camera** frames (`/ws/camera` + `v4l2loopback` support).
  - **Two-Way PipeWire Audio & Proximity Auto-Lock/Unlock:** Stream desktop audio to phone headphones (`/ws/audio`) **and** cast phone audio to desktop PipeWire speakers (**AirPlay Receiver**, `/ws/audio-in`), plus optional **Proximity Auto-Lock** when leaving LAN range and **Biometric Unlock** when you return.
- **KDE Connect & Apple Continuity-Grade Zero-Drain Android Power Engine**
  - **100% Event-Driven `ConnectivityManager.NetworkCallback`:** Zero blind reconnect loops! When you walk out onto mobile data (`5G`/`LTE`) without Tailscale or sit on unknown coffee-shop Wi-Fi, OmaLink hibernates (`0` timers, `0` sockets) and wakes instantaneously (`0 ms`) the moment your home Wi-Fi or Tailscale interface comes up.
  - **Screen-Off IEEE 802.11 DTIM Radio Sleep & Doze Hibernation:** Freezes all background HTTP polling and disables client-initiated WebSocket pings (`pingInterval = null`) whenever your phone screen turns off (`ACTION_SCREEN_OFF`) or enters Android Doze — keeping the Wi-Fi radio asleep until a real push (`phone.ring`, `security.challenge`, `session.needs_response`) arrives, with zero `WakeLock`s.
- **Interactive PTY Terminal, 2-Way File Explorer & Hardened Security**
  - Full login shell over WebSockets (`/ws/terminal`) with `xterm` and 2-way file browser/preview/Trash.
  - **Defense-in-Depth Security:** Pinned TLS 1.2+ across both LAN and Tailscale (`WizardTlsOverrides`), **Hardware-Backed AndroidKeyStore AES-256-GCM Token Vault (with key-bound AAD)**, `Os.fstat` UID confused-deputy protection on Android Share intents, single-use biometric challenge nonces on `system.unlock`, strict agent/`conversation_id` allowlists, ancestor-protected path blocklists (`~/.ssh`, `~/.gnupg`, `~/.config/omalink`, `/proc`), and request-bound confirmations for pairing, sharing, Reverse Handoff, AirDrop, and Phone Mirroring.

---

## Project Structure

- `manifest.json` — Root Omarchy Plugin Marketplace manifest (`omalink.panel`, validated with `omarchy plugin validate .`).
- `install.sh` — Idempotent non-interactive installer, runtime SHA-256 digest verifier, health checker (`--check --json`), and uninstaller for Omarchy Linux.
- `AGENTS.md` — Architecture, marketplace rules, security invariants, and build/test commands for AI coding agents working on this repo.
- `AGENT_INSTALL.md` — Dedicated runbook & copy-paste prompt for AI agents installing OmaLink inside Omarchy.
- `bridge/` — Pure Python 3.11+ HTTP + WebSocket server (`omarchy_wizard_bridge.py`), OS control (`omarchy_control.py`), Continuity (`omarchy_continuity.py`), Wayland Remote Desktop (`omarchy_desktop.py`), File Explorer (`omarchy_files.py`), PTY Terminal (`omarchy_pty.py`), and unit test suite (`test_bridge.py`).
- `omarchy-plugin/` — Omarchy top-bar status badge (`omalink.panel`, `Panel.qml`, `WizardIcon.qml`, `status.py`) with live pairing QR code, 1-click bridge auto-setup, connected devices, and quick replies.
- `android_app/` — Flutter Android app (`io.github.m30w_m1x.omalink`) with Material 3 dynamic Omarchy theming, 5 animated avatars & switchable launcher icons, Quick Settings Tile, and Home Screen Widget.
- `.github/workflows/build.yml` — CI workflow running Python bridge tests, `flutter analyze`, `flutter test`, and publishing `app-release.apk` on version tags (`v*`).

---

## Uninstall / Removal

If installed via `omarchy plugin add`:

```bash
omarchy plugin remove omalink.panel
systemctl --user disable --now omalink-bridge.service
rm -f ~/.config/systemd/user/omalink-bridge.service
systemctl --user daemon-reload
```

Or using the included uninstaller:

```bash
./install.sh --uninstall        # keeps ~/.config/omalink token
./install.sh --uninstall --purge # also deletes ~/.config/omalink
```

---

## Development & Testing

### Bridge Tests (Python 3.11+)

```bash
PYTHONPATH=bridge python3 -m unittest discover -s bridge -v
```

### Flutter App Analysis, Tests & APK Build

```bash
cd android_app
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```
