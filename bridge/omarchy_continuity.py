#!/usr/bin/env python3
"""Phone-to-Omarchy Continuity helpers: notifications, calls, clipboard, app handoff."""

from __future__ import annotations

import asyncio
import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import ssl
import subprocess
import sys
import threading
import time
from typing import Any
import urllib.request
import uuid

import omarchy_control
import omarchy_desktop


_MAX_HISTORY = 50
_RECENT_NOTIFICATIONS: list[dict[str, Any]] = []
_RECENT_HANDOFFS: list[dict[str, Any]] = []
_PAUSED_MEDIA_BUS: str = ""
_ACTIVE_CALL: dict[str, Any] = {
    "active": False,
    "caller": "",
    "state": "idle",
    "updated_at": "",
}
_LATEST_PHONE_CAMERA_JPEG: bytes = b""
_LATEST_PHONE_MIRROR_JPEG: bytes = b""
_PHONE_DEVICE: dict[str, Any] = {
    "name": "",
    "battery": None,
    "charging": False,
    "network_type": "",
    "signal_bars": None,
    "hotspot_active": False,
    "client_id": "",
    "updated_at": "",
}

_URL_RE = re.compile(r"((?:https?://|spotify:)[^\s<>\"']+)", re.IGNORECASE)
_OTP_CONTEXT_RE = re.compile(
    r"\b(?:otp|code|verif(?:y|ication)|passcode|2fa|one[\s-]?time|security|login|sign[\s-]?in|pin|auth(?:enticat\w*)?)\b",
    re.IGNORECASE,
)
_OTP_CODE_RE = re.compile(r"(?<![A-Za-z0-9@./-])(\d{3}-\d{3}|\d{4,8})(?![A-Za-z0-9@./-])")
_PNG_HEADER = b"\x89PNG\r\n\x1a\n"
_MAX_CLIP_IMAGE_BYTES = 5 * 1024 * 1024

_PACKAGE_TO_APP = {
    "com.android.chrome": "browser",
    "com.chrome.beta": "browser",
    "com.chrome.dev": "browser",
    "com.chrome.canary": "browser",
    "org.chromium.chrome": "browser",
    "org.mozilla.firefox": "browser",
    "org.mozilla.fenix": "browser",
    "com.brave.browser": "browser",
    "com.opera.browser": "browser",
    "com.microsoft.emmx": "browser",
    "com.vivaldi.browser": "browser",
    "com.duckduckgo.mobile.android": "browser",
    "com.spotify.music": "spotify",
    "org.thoughtcrime.securesms": "signal",
    "com.onepassword.android": "1password",
    "com.agilebits.onepassword": "1password",
    "com.termux": "terminal",
    "com.google.android.apps.nbu.files": "files",
    "com.google.android.youtube": "browser",
}

_DESKTOP_APPS: list[dict[str, Any]] = [
    {
        "id": "browser",
        "label": "Chrome / Browser",
        "bin": ["omarchy-launch-browser", "chromium", "google-chrome", "firefox"],
    },
    {
        "id": "spotify",
        "label": "Spotify",
        "bin": ["omarchy-launch-spotify", "spotify"],
    },
    {
        "id": "terminal",
        "label": "Terminal",
        "bin": ["omarchy-launch-terminal", "kitty", "alacritty", "ghostty"],
    },
    {
        "id": "files",
        "label": "Files",
        "bin": ["omarchy-launch-nautilus", "nautilus"],
    },
    {
        "id": "editor",
        "label": "Editor",
        "bin": ["omarchy-launch-editor"],
    },
    {
        "id": "signal",
        "label": "Signal",
        "bin": ["omarchy-launch-signal", "signal-desktop"],
    },
    {
        "id": "1password",
        "label": "1Password",
        "bin": ["omarchy-launch-1password", "1password"],
    },
]


def _utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def resolve_session_env() -> dict[str, str]:
    """Build environment with Wayland, D-Bus, and Omarchy bin directories."""
    env = omarchy_desktop.resolve_wayland_env()
    uid = os.getuid()
    env.setdefault("DBUS_SESSION_BUS_ADDRESS", f"unix:path=/run/user/{uid}/bus")
    path = env.get("PATH", "")
    omarchy_bin = "/usr/share/omarchy/bin"
    if omarchy_bin not in path.split(":"):
        env["PATH"] = f"{omarchy_bin}:{path}" if path else omarchy_bin
    return env


def _spawn_detached(cmd: list[str], env: dict[str, str]) -> bool:
    try:
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=env,
            start_new_session=True,
            close_fds=True,
        )
        return True
    except OSError:
        return False


def extract_first_url(text: str | None) -> str | None:
    """Extract the first HTTP(S) or Spotify URI from shared text."""
    if not text:
        return None
    match = _URL_RE.search(text.strip())
    if not match:
        return None
    url = match.group(1).rstrip(".,);:\"'!?]")
    return url or None


def resolve_app_key(
    app: str | None = None,
    package_name: str | None = None,
    url: str | None = None,
) -> str:
    """Resolve an Android package, app hint, or URL to a canonical Omarchy app key."""
    if app:
        cleaned = app.strip().lower()
        alias = {
            "chrome": "browser",
            "chromium": "browser",
            "firefox": "browser",
            "web": "browser",
            "nautilus": "files",
        }.get(cleaned, cleaned)
        if any(item["id"] == alias for item in _DESKTOP_APPS):
            return alias

    if package_name:
        mapped = _PACKAGE_TO_APP.get(package_name.strip().lower())
        if mapped:
            return mapped

    if url:
        lower = url.lower()
        if lower.startswith("spotify:") or "open.spotify.com" in lower:
            return "spotify"
        return "browser"

    return ""


def detect_available_apps() -> list[dict[str, Any]]:
    """Return available desktop Continuity app targets on this Omarchy system."""
    env = resolve_session_env()
    path_str = env.get("PATH", "")
    results: list[dict[str, Any]] = []
    for item in _DESKTOP_APPS:
        found = next(
            (b for b in item["bin"] if shutil.which(b, path=path_str) is not None),
            None,
        )
        results.append({
            "id": item["id"],
            "label": item["label"],
            "available": found is not None,
            "launcher": found or "",
        })
    return results


def extract_otp_code(text: str | None) -> str:
    """Extract a 4-8 digit 2FA/OTP verification code when OTP context keywords are present."""
    if not text:
        return ""
    cleaned = text.strip()
    if not _OTP_CONTEXT_RE.search(cleaned):
        return ""
    for match in _OTP_CODE_RE.finditer(cleaned):
        raw = match.group(1).replace("-", "")
        if 4 <= len(raw) <= 8:
            # Skip obvious 4-digit calendar years unless explicitly 6+ digits
            if len(raw) == 4 and 1990 <= int(raw) <= 2099:
                continue
            return raw
    return ""


def handle_call_media_pause_sync(call_state: str, auto_pause: bool = True) -> dict[str, Any]:
    """Pause active MPRIS desktop media when a phone call begins and resume when it ends."""
    global _PAUSED_MEDIA_BUS
    state = (call_state or "").strip().lower()
    if not auto_pause:
        return {"ok": True, "action": "disabled"}

    if state in {"ringing", "offhook", "incoming", "active"}:
        if state in {"offhook", "active"} and _ACTIVE_CALL.get("active"):
            _ACTIVE_CALL["state"] = "active"
            _ACTIVE_CALL["updated_at"] = _utc_now()
        try:
            primary, _ = omarchy_control._read_media_players()
        except Exception:
            primary = {}
        bus = str(primary.get("bus_name", "")).strip() if isinstance(primary, dict) else ""
        status = str(primary.get("status", "")).strip().lower() if isinstance(primary, dict) else ""
        if bus and status == "playing":
            ok, msg = omarchy_control._dispatch_media_action("media.pause", {"bus_name": bus})
            if ok:
                _PAUSED_MEDIA_BUS = bus
            return {"ok": ok, "action": "paused", "bus_name": bus, "message": msg}
        return {"ok": True, "action": "noop"}

    if state in {"idle", "ended", "disconnected"}:
        _ACTIVE_CALL["active"] = False
        _ACTIVE_CALL["caller"] = ""
        _ACTIVE_CALL["state"] = "idle"
        _ACTIVE_CALL["updated_at"] = _utc_now()

    if state in {"idle", "ended", "disconnected"} and _PAUSED_MEDIA_BUS:
        bus = _PAUSED_MEDIA_BUS
        _PAUSED_MEDIA_BUS = ""
        ok, msg = omarchy_control._dispatch_media_action("media.play", {"bus_name": bus})
        return {"ok": ok, "action": "resumed", "bus_name": bus, "message": msg}

    return {"ok": True, "action": "noop"}


def send_desktop_notification_sync(
    *,
    title: str,
    body: str = "",
    app_name: str = "Phone",
    package_name: str = "",
    category: str = "notification",
    urgency: str = "normal",
    caller: str = "",
    can_reply: bool = False,
    reply_id: str = "",
    call_state: str = "",
    auto_pause_media: bool = True,
) -> dict[str, Any]:
    """Display a notification or incoming call popup on the Omarchy desktop via notify-send."""
    env = resolve_session_env()
    norm_cat = (category or "notification").strip().lower()
    if norm_cat not in {"call", "message", "continuity", "notification"}:
        norm_cat = "notification"

    norm_urgency = (urgency or "normal").strip().lower()
    if norm_cat == "call":
        norm_urgency = "critical"
    elif norm_urgency not in {"low", "normal", "critical"}:
        norm_urgency = "normal"

    display_title = title.strip() or (caller.strip() if caller else "Notification")
    display_body = body.strip()

    if norm_cat == "call":
        summary = f"📞 Incoming Call: {caller.strip() or display_title}"
        popup_body = display_body or "Ringing on your Android phone"
        icon = "call-start"
        timeout_ms = "15000"
    elif norm_cat == "message":
        prefix = f"{app_name.strip()}: " if app_name.strip() and app_name.strip().lower() != "phone" else ""
        summary = f"💬 {prefix}{display_title}"
        popup_body = display_body or "New message"
        icon = "mail-message-new"
        timeout_ms = "8000"
    elif norm_cat == "continuity":
        summary = f"✨ {display_title}"
        popup_body = display_body
        icon = "computer"
        timeout_ms = "5000"
    else:
        prefix = f"{app_name.strip()}: " if app_name.strip() and app_name.strip().lower() != "phone" else ""
        summary = f"📱 {prefix}{display_title}"
        popup_body = display_body
        icon = "phone"
        timeout_ms = "6500"

    notified = False
    notify_bin = shutil.which("notify-send", path=env.get("PATH"))
    if notify_bin:
        cmd = [
            notify_bin,
            "-a",
            "OmaLink Phone",
            "-u",
            norm_urgency,
            "-i",
            icon,
            "-t",
            timeout_ms,
            "--",
            summary,
            popup_body,
        ]
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=3.0, env=env)
            notified = res.returncode == 0
        except (subprocess.SubprocessError, OSError):
            notified = False

    otp_code = extract_otp_code(f"{display_title} {display_body}")
    media_pause_result: dict[str, Any] = {}
    if norm_cat == "call":
        effective_call_state = call_state.strip().lower() or "ringing"
        _ACTIVE_CALL["active"] = effective_call_state in {"ringing", "incoming", "offhook", "active"}
        _ACTIVE_CALL["caller"] = (caller.strip() or display_title)[:64]
        _ACTIVE_CALL["state"] = effective_call_state
        _ACTIVE_CALL["updated_at"] = _utc_now()
        media_pause_result = handle_call_media_pause_sync(effective_call_state, auto_pause=auto_pause_media)

    entry = {
        "id": uuid.uuid4().hex[:10],
        "ts": _utc_now(),
        "category": norm_cat,
        "urgency": norm_urgency,
        "app_name": app_name.strip() or "Phone",
        "package_name": package_name.strip(),
        "title": summary,
        "body": popup_body,
        "notified": notified,
        "can_reply": bool(can_reply and reply_id.strip()),
        "reply_id": reply_id.strip(),
        "otp_code": otp_code,
        "media_action": media_pause_result.get("action", ""),
    }
    _RECENT_NOTIFICATIONS.insert(0, entry)
    del _RECENT_NOTIFICATIONS[_MAX_HISTORY:]
    return entry


def _phone_state_file() -> Path:
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else Path.home() / ".config"
    return base / "omalink" / "phone_device.json"


def _load_persisted_phone_state() -> None:
    if _PHONE_DEVICE.get("name"):
        return
    p = _phone_state_file()
    if not p.is_file():
        return
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
        if isinstance(raw, dict):
            name = str(raw.get("name", "")).strip()[:48]
            if name and name.lower() not in ("android", "android companion"):
                _PHONE_DEVICE["name"] = name
            bat = raw.get("battery")
            if isinstance(bat, (int, float)) and _PHONE_DEVICE.get("battery") is None:
                _PHONE_DEVICE["battery"] = max(0, min(100, int(bat)))
            if "charging" in raw and not _PHONE_DEVICE.get("updated_at"):
                _PHONE_DEVICE["charging"] = bool(raw.get("charging", False))
    except Exception:
        pass


def update_phone_device_state(
    *,
    name: str = "",
    battery: int | None = None,
    charging: bool = False,
    network_type: str | None = None,
    signal_bars: int | None = None,
    hotspot_active: bool | None = None,
    client_id: str | None = None,
) -> dict[str, Any]:
    clean_name = name.strip()[:48]
    if clean_name and clean_name.lower() != "android":
        _PHONE_DEVICE["name"] = clean_name
    elif clean_name and not _PHONE_DEVICE.get("name"):
        _PHONE_DEVICE["name"] = clean_name
    if battery is not None:
        _PHONE_DEVICE["battery"] = max(0, min(100, int(battery)))
    _PHONE_DEVICE["charging"] = bool(charging)
    if network_type is not None:
        _PHONE_DEVICE["network_type"] = network_type.strip()[:16]
    if signal_bars is not None:
        _PHONE_DEVICE["signal_bars"] = max(0, min(4, int(signal_bars)))
    if hotspot_active is not None:
        _PHONE_DEVICE["hotspot_active"] = bool(hotspot_active)
    if client_id is not None:
        _PHONE_DEVICE["client_id"] = client_id.strip()[:64]
    _PHONE_DEVICE["updated_at"] = _utc_now()
    try:
        p = _phone_state_file()
        p.parent.mkdir(parents=True, exist_ok=True)
        persisted = {k: v for k, v in _PHONE_DEVICE.items() if k != "client_id"}
        fd = os.open(str(p), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, json.dumps(persisted).encode("utf-8"))
        finally:
            os.close(fd)
    except Exception:
        pass
    return dict(_PHONE_DEVICE)


def get_phone_device_state() -> dict[str, Any]:
    _load_persisted_phone_state()
    return dict(_PHONE_DEVICE)


def get_active_call_state() -> dict[str, Any] | None:
    if not _ACTIVE_CALL.get("active"):
        return None
    return dict(_ACTIVE_CALL)


def set_latest_camera_jpeg(frame: bytes) -> None:
    global _LATEST_PHONE_CAMERA_JPEG
    if frame.startswith(b"\xff\xd8\xff") and len(frame) <= 2 * 1024 * 1024:
        _LATEST_PHONE_CAMERA_JPEG = frame


def clear_camera_jpeg() -> None:
    global _LATEST_PHONE_CAMERA_JPEG
    _LATEST_PHONE_CAMERA_JPEG = b""


def get_latest_camera_jpeg() -> bytes:
    return _LATEST_PHONE_CAMERA_JPEG


def set_latest_phone_mirror_jpeg(frame: bytes) -> None:
    global _LATEST_PHONE_MIRROR_JPEG
    if frame.startswith(b"\xff\xd8\xff") and len(frame) <= 2 * 1024 * 1024:
        _LATEST_PHONE_MIRROR_JPEG = frame


def clear_phone_mirror_jpeg() -> None:
    global _LATEST_PHONE_MIRROR_JPEG
    _LATEST_PHONE_MIRROR_JPEG = b""


def get_latest_phone_mirror_jpeg() -> bytes:
    return _LATEST_PHONE_MIRROR_JPEG


def detect_desktop_handoff_target_sync(explicit_url: str = "") -> dict[str, Any]:
    """Resolve an explicit or clipboard URI (`https`, `http`, `spotify`, `mailto`) for Reverse Handoff."""
    candidate = explicit_url.strip()
    if not candidate:
        clip = get_clipboard_sync(max_chars=4096)
        candidate = extract_first_url(str(clip.get("text", ""))) or ""
    if not candidate:
        return {"ok": False, "error": "Copy a URL on desktop first or pass an explicit URL"}
    lower = candidate.lower()
    if not lower.startswith(("https://", "http://", "spotify:", "mailto:")):
        return {"ok": False, "error": "Unsupported URI scheme for Reverse Handoff"}
    win_title = ""
    env = resolve_session_env()
    hyprctl = shutil.which("hyprctl", path=env.get("PATH"))
    if hyprctl:
        try:
            res = subprocess.run([hyprctl, "activewindow", "-j"], capture_output=True, text=True, timeout=1.5, env=env)
            if res.returncode == 0 and res.stdout.strip():
                win = json.loads(res.stdout)
                if isinstance(win, dict):
                    win_title = str(win.get("title", "")).strip()[:80]
        except Exception:
            pass
    return {"ok": True, "url": candidate[:2048], "title": win_title or candidate[:80]}


def _has_gtk4_viewer() -> bool:
    try:
        import gi  # type: ignore[import-not-found]
        gi.require_version("Gtk", "4.0")
        gi.require_version("Gdk", "4.0")
        return True
    except Exception:
        return False


def launch_phone_mirror_window_sync(viewer_url: str, phone_ip: str = "") -> dict[str, Any]:
    """Launch scrcpy if ADB is attached, else open OmaLink's native GTK4 Wayland Phone Mirror viewer."""
    env = resolve_session_env()
    path_str = env.get("PATH", "")
    scrcpy_bin = shutil.which("scrcpy", path=path_str)
    adb_bin = shutil.which("adb", path=path_str)
    if scrcpy_bin and adb_bin:
        try:
            devs = subprocess.run([adb_bin, "devices"], capture_output=True, text=True, timeout=2.0, env=env)
            has_dev = any(
                ln.strip().endswith("\tdevice")
                for ln in devs.stdout.splitlines()[1:]
            )
            if has_dev and _spawn_detached([scrcpy_bin, "--window-title=OmaLink Phone Mirror"], env):
                return {"ok": True, "mode": "scrcpy", "message": "Launched scrcpy Phone Mirror"}
        except Exception:
            pass

    # Prefer native GTK4 Wayland viewer verified against cert.pem (avoids browser self-signed TLS block & URL bar)
    if _has_gtk4_viewer() and "/phone-mirror" in viewer_url:
        frame_url = viewer_url.replace("/phone-mirror?", "/phone-mirror/frame.jpg?", 1)
        cfg_dir = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config")) / "omalink"
        cert_file = cfg_dir / "cert.pem"
        dev_name = str(get_phone_device_state().get("name") or "Phone").strip() or "Phone"
        viewer_env = dict(env)
        viewer_env["OMALINK_MIRROR_FRAME_URL"] = frame_url
        viewer_env["OMALINK_MIRROR_CERT"] = str(cert_file) if cert_file.is_file() else ""
        viewer_env["OMALINK_MIRROR_DEVICE"] = dev_name
        if _spawn_detached([sys.executable, str(Path(__file__).resolve()), "--gtk-mirror-viewer"], viewer_env):
            return {"ok": True, "mode": "gtk4", "message": f"Opened native Wayland Phone Mirror ({dev_name})"}

    for bin_name in ("omarchy-launch-webapp", "xdg-open"):
        resolved = shutil.which(bin_name, path=path_str)
        if resolved:
            cmd = [resolved, viewer_url] if bin_name == "omarchy-launch-webapp" else [resolved, "--", viewer_url]
            if _spawn_detached(cmd, env):
                return {"ok": True, "mode": "web", "url": viewer_url, "message": "Opened OmaLink Phone Mirror window"}
    return {"ok": False, "error": "No desktop launcher found for Phone Mirror"}


def latest_replyable_notification() -> dict[str, Any] | None:
    for item in _RECENT_NOTIFICATIONS:
        if item.get("can_reply") and item.get("reply_id"):
            return dict(item)
    return None


def latest_otp_notification(max_age_sec: int = 300) -> dict[str, Any] | None:
    now = datetime.now(timezone.utc)
    for item in _RECENT_NOTIFICATIONS:
        code = str(item.get("otp_code", "")).strip()
        if not code:
            continue
        try:
            ts = datetime.fromisoformat(str(item.get("ts", "")))
            if (now - ts).total_seconds() > max_age_sec:
                continue
        except Exception:
            pass
        return {
            "code": code,
            "title": str(item.get("title", "")),
            "app_name": str(item.get("app_name", "Phone")),
            "ts": str(item.get("ts", "")),
        }
    return None


def clipboard_history_path() -> Path:
    return Path.home() / ".local" / "state" / "omarchy" / "clipboard-history.json"


def clipboard_history_mtime() -> float:
    p = clipboard_history_path()
    try:
        return p.stat().st_mtime if p.is_file() else 0.0
    except OSError:
        return 0.0


def _is_sensitive_clipboard_entry(txt: str, redact_secret: str = "") -> bool:
    low = txt.lower()
    if "omalink://pair" in low or "omarchy-wizard://pair" in low:
        return True
    if redact_secret and len(redact_secret) >= 12 and redact_secret in txt:
        return True
    return False


def read_clipboard_history_sync(limit: int = 20, redact_secret: str = "") -> list[str]:
    """Read Omarchy's native clipboard history JSON entries, omitting OmaLink pairing secrets."""
    p = clipboard_history_path()
    if not p.is_file():
        return []
    try:
        raw = json.loads(p.read_text(encoding="utf-8", errors="replace"))
        if not isinstance(raw, list):
            return []
        items: list[str] = []
        for entry in raw:
            if isinstance(entry, dict) and entry.get("type") == "text":
                txt = str(entry.get("text", "")).strip()
                if txt and not _is_sensitive_clipboard_entry(txt, redact_secret) and txt not in items:
                    items.append(txt[:2000])
            if len(items) >= limit:
                break
        return items
    except Exception:
        return []


def set_clipboard_sync(text: str, notify: bool = False) -> dict[str, Any]:
    """Write UTF-8 text to the Wayland desktop clipboard via `wl-copy`."""
    env = resolve_session_env()
    wl_copy = shutil.which("wl-copy", path=env.get("PATH"))
    ok = False
    message = ""

    if not wl_copy:
        message = "wl-copy is not installed on this host."
    else:
        try:
            proc = subprocess.Popen(
                [wl_copy],
                stdin=subprocess.PIPE,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                env=env,
                close_fds=True,
            )
            proc.communicate(text.encode("utf-8"), timeout=2.0)
            ok = proc.returncode == 0
            message = "Clipboard synced to Omarchy." if ok else f"wl-copy exited {proc.returncode}"
        except (subprocess.SubprocessError, OSError) as exc:
            message = str(exc)

    if ok and notify:
        preview = text.strip().replace("\n", " ")
        if len(preview) > 90:
            preview = preview[:89] + "…"
        send_desktop_notification_sync(
            title="Clipboard from Phone",
            body=preview,
            app_name="Continuity",
            category="continuity",
        )

    return {"ok": ok, "length": len(text), "preview": text[:160], "message": message}


def get_clipboard_sync(max_chars: int = 16000) -> dict[str, Any]:
    """Read current text from the Wayland desktop clipboard via `wl-paste`."""
    env = resolve_session_env()
    wl_paste = shutil.which("wl-paste", path=env.get("PATH"))
    if not wl_paste:
        return {"ok": False, "text": "", "error": "wl-paste not found"}

    try:
        res = subprocess.run(
            [wl_paste, "--no-newline"],
            capture_output=True,
            timeout=2.0,
            env=env,
        )
        if res.returncode != 0:
            return {"ok": True, "text": "", "empty": True}
        text = res.stdout.decode("utf-8", errors="replace")
        truncated = len(text) > max_chars
        if truncated:
            text = text[:max_chars]
        return {"ok": True, "text": text, "empty": len(text) == 0, "truncated": truncated}
    except (subprocess.SubprocessError, OSError) as exc:
        return {"ok": False, "text": "", "error": str(exc)}


def get_clipboard_image_sync(max_bytes: int = _MAX_CLIP_IMAGE_BYTES) -> dict[str, Any]:
    """Read current PNG image from the Wayland desktop clipboard via `wl-paste --type image/png`."""
    env = resolve_session_env()
    wl_paste = shutil.which("wl-paste", path=env.get("PATH"))
    if not wl_paste:
        return {"ok": False, "error": "wl-paste not found"}
    try:
        res = subprocess.run(
            [wl_paste, "--type", "image/png"],
            capture_output=True,
            timeout=3.0,
            env=env,
        )
        if res.returncode != 0 or not res.stdout:
            return {"ok": True, "empty": True, "mime": "image/png", "data_base64": ""}
        if len(res.stdout) > max_bytes:
            return {"ok": False, "error": f"Clipboard image exceeds {max_bytes // (1024 * 1024)} MB limit"}
        if not res.stdout.startswith(_PNG_HEADER):
            return {"ok": False, "error": "Clipboard payload is not a valid PNG image"}
        return {
            "ok": True,
            "empty": False,
            "mime": "image/png",
            "size": len(res.stdout),
            "data_base64": base64.b64encode(res.stdout).decode("ascii"),
        }
    except (subprocess.SubprocessError, OSError) as exc:
        return {"ok": False, "error": str(exc)}


def set_clipboard_image_sync(png_bytes: bytes, notify: bool = False) -> dict[str, Any]:
    """Write a PNG image to the Wayland desktop clipboard via `wl-copy --type image/png`."""
    if not png_bytes or not png_bytes.startswith(_PNG_HEADER):
        return {"ok": False, "error": "Invalid PNG image data"}
    if len(png_bytes) > _MAX_CLIP_IMAGE_BYTES:
        return {"ok": False, "error": f"Image exceeds {_MAX_CLIP_IMAGE_BYTES // (1024 * 1024)} MB limit"}
    env = resolve_session_env()
    wl_copy = shutil.which("wl-copy", path=env.get("PATH"))
    if not wl_copy:
        return {"ok": False, "error": "wl-copy is not installed on this host."}
    try:
        proc = subprocess.Popen(
            [wl_copy, "--type", "image/png"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=env,
            close_fds=True,
        )
        proc.communicate(png_bytes, timeout=3.0)
        ok = proc.returncode == 0
        if ok and notify:
            send_desktop_notification_sync(
                title="Image Clipboard from Phone",
                body=f"Copied {len(png_bytes) // 1024} KB PNG image to clipboard",
                app_name="Continuity",
                category="continuity",
            )
        return {"ok": ok, "size": len(png_bytes), "mime": "image/png"}
    except (subprocess.SubprocessError, OSError) as exc:
        return {"ok": False, "error": str(exc)}


def _launch_app_or_url(
    app_key: str,
    url: str | None,
    env: dict[str, str],
) -> tuple[bool, str, str]:
    path_str = env.get("PATH", "")

    if url:
        cleaned_url = url.strip()
        if cleaned_url.startswith("-"):
            return False, "Refusing URL starting with '-'", ""
        lower = cleaned_url.lower()
        # Allowlist only spotify:, http://, and https:// URI schemes
        if lower.startswith("spotify:"):
            spotify_bin = shutil.which("spotify", path=path_str)
            if spotify_bin and _spawn_detached([spotify_bin, f"--uri={cleaned_url}"], env):
                return True, f"Opened in Spotify: {cleaned_url}", "spotify"
            xdg = shutil.which("xdg-open", path=path_str)
            if xdg and _spawn_detached([xdg, "--", cleaned_url], env):
                return True, f"Opened Spotify URI on Omarchy: {cleaned_url}", "xdg-open"
            return False, "Spotify is not installed on this host.", ""

        if lower.startswith(("http://", "https://")):
            launcher = shutil.which("omarchy-launch-browser", path=path_str)
            if launcher and _spawn_detached([launcher, cleaned_url], env):
                return True, f"Opened link on Omarchy: {cleaned_url}", Path(launcher).name
            xdg = shutil.which("xdg-open", path=path_str)
            if xdg and _spawn_detached([xdg, "--", cleaned_url], env):
                return True, f"Opened link on Omarchy: {cleaned_url}", "xdg-open"
            return False, "No URL launcher (omarchy-launch-browser / xdg-open) found.", ""

        return False, "Unsupported URI scheme (only https://, http://, and spotify: are allowed).", ""

    for item in _DESKTOP_APPS:
        if item["id"] == app_key:
            for bin_name in item["bin"]:
                resolved = shutil.which(bin_name, path=path_str)
                if resolved and _spawn_detached([resolved], env):
                    return True, f"Launched {item['label']} on Omarchy.", bin_name
            return False, f"{item['label']} is not available on this host.", ""

    return False, "Nothing to open or copy.", ""


def handoff_to_desktop_sync(
    *,
    url: str = "",
    text: str = "",
    subject: str = "",
    app: str = "",
    package_name: str = "",
    copy_to_clipboard: bool = True,
) -> dict[str, Any]:
    """Continue a URL, app session, or snippet from the phone on Omarchy."""
    env = resolve_session_env()
    raw_url = url.strip() or (extract_first_url(text) or "")
    raw_text = text.strip()
    resolved_app = resolve_app_key(app=app, package_name=package_name, url=raw_url)

    ok = False
    kind = "clipboard"
    launcher = ""
    message = ""

    if raw_url or resolved_app:
        ok, message, launcher = _launch_app_or_url(resolved_app or "browser", raw_url or None, env)
        kind = "url" if raw_url else "app"
        if raw_text and copy_to_clipboard and not raw_url:
            set_clipboard_sync(raw_text, notify=False)
        elif raw_url and copy_to_clipboard:
            set_clipboard_sync(raw_url, notify=False)

        if ok:
            notify_body = subject.strip() or raw_url or f"Opened {resolved_app}"
            send_desktop_notification_sync(
                title="Continued from Phone",
                body=notify_body,
                app_name="Continuity",
                category="continuity",
            )
    elif raw_text:
        clip_res = set_clipboard_sync(raw_text, notify=True)
        ok = clip_res["ok"]
        message = clip_res["message"]
        launcher = "wl-copy"
        kind = "clipboard"
    else:
        return {"ok": False, "error": "Provide 'url', 'text', or 'app' for handoff."}

    record = {
        "id": uuid.uuid4().hex[:10],
        "ts": _utc_now(),
        "ok": ok,
        "kind": kind,
        "app": resolved_app,
        "url": raw_url,
        "subject": subject.strip(),
        "launcher": launcher,
        "message": message,
    }
    _RECENT_HANDOFFS.insert(0, record)
    del _RECENT_HANDOFFS[_MAX_HISTORY:]
    return record


async def notify_desktop(**kwargs: Any) -> dict[str, Any]:
    return await asyncio.to_thread(send_desktop_notification_sync, **kwargs)


async def set_clipboard(text: str, notify: bool = False) -> dict[str, Any]:
    return await asyncio.to_thread(set_clipboard_sync, text, notify)


async def get_clipboard() -> dict[str, Any]:
    return await asyncio.to_thread(get_clipboard_sync)


async def get_clipboard_image() -> dict[str, Any]:
    return await asyncio.to_thread(get_clipboard_image_sync)


async def set_clipboard_image(png_bytes: bytes, notify: bool = False) -> dict[str, Any]:
    return await asyncio.to_thread(set_clipboard_image_sync, png_bytes, notify)


async def handle_call_media_pause(call_state: str, auto_pause: bool = True) -> dict[str, Any]:
    return await asyncio.to_thread(handle_call_media_pause_sync, call_state, auto_pause)


async def handoff_to_desktop(**kwargs: Any) -> dict[str, Any]:
    return await asyncio.to_thread(handoff_to_desktop_sync, **kwargs)


async def read_continuity_state(redact_secret: str = "") -> dict[str, Any]:
    clip = await get_clipboard()
    apps = await asyncio.to_thread(detect_available_apps)
    if isinstance(clip, dict):
        clip_txt = str(clip.get("text", ""))
        if _is_sensitive_clipboard_entry(clip_txt, redact_secret):
            clip = {"ok": True, "text": ""}
    return {
        "clipboard": clip,
        "clipboard_history": [],
        "apps": apps,
        "phone": get_phone_device_state(),
        "active_call": get_active_call_state(),
        "replyable_notification": latest_replyable_notification(),
        "otp_notification": latest_otp_notification(),
        "recent_notifications": list(_RECENT_NOTIFICATIONS[:20]),
        "recent_handoffs": list(_RECENT_HANDOFFS[:20]),
    }


def _run_gtk_mirror_viewer() -> int:
    """Native GTK4 Wayland Phone Mirror window verifying loopback TLS via cert.pem."""
    frame_url = os.environ.get("OMALINK_MIRROR_FRAME_URL", "").strip()
    cert_path = os.environ.get("OMALINK_MIRROR_CERT", "").strip()
    dev_name = os.environ.get("OMALINK_MIRROR_DEVICE", "Phone").strip() or "Phone"
    if not frame_url.startswith(("https://127.0.0.1:", "http://127.0.0.1:", "https://[::1]:", "http://[::1]:")):
        return 2

    import gi  # type: ignore[import-not-found]
    gi.require_version("Gtk", "4.0")
    gi.require_version("Gdk", "4.0")
    from gi.repository import Gdk, GLib, Gtk  # type: ignore[import-not-found]

    ssl_ctx: ssl.SSLContext | None = None
    if frame_url.startswith("https://"):
        if not cert_path or not Path(cert_path).is_file():
            return 3
        ssl_ctx = ssl.create_default_context(cafile=cert_path)
        ssl_ctx.minimum_version = ssl.TLSVersion.TLSv1_2

    stop_flag = threading.Event()
    app = Gtk.Application(application_id="io.github.m30w_m1x.omalink.mirror")

    def on_activate(gtk_app: Any) -> None:
        css = Gtk.CssProvider()
        css.load_from_data(
            b"window { background-color: #0d0f18; color: #c0caf5; }"
            b".hint { color: #9aa5ce; font-family: monospace; font-size: 13px; padding: 24px; }"
        )
        display = Gdk.Display.get_default()
        if display is not None:
            Gtk.StyleContext.add_provider_for_display(
                display, css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            )

        win = Gtk.ApplicationWindow(application=gtk_app)
        win.set_title(f"OmaLink · {dev_name}")
        win.set_default_size(390, 820)

        stack = Gtk.Overlay()
        picture = Gtk.Picture()
        picture.set_can_shrink(True)
        picture.set_content_fit(Gtk.ContentFit.CONTAIN)
        picture.set_hexpand(True)
        picture.set_vexpand(True)
        stack.set_child(picture)

        hint = Gtk.Label(
            label=f"Waiting for {dev_name} screen stream…\n\nTap 'Start Mirroring' on your phone\n(or tap 'Mirror Phone to PC' in Continuity)"
        )
        hint.set_justify(Gtk.Justification.CENTER)
        hint.add_css_class("hint")
        hint.set_valign(Gtk.Align.CENTER)
        hint.set_halign(Gtk.Align.CENTER)
        stack.add_overlay(hint)

        win.set_child(stack)
        win.connect("close-request", lambda *_: (stop_flag.set(), False)[1])
        win.present()

        def apply_jpeg(raw_jpeg: bytes) -> bool:
            try:
                tex = Gdk.Texture.new_from_bytes(GLib.Bytes.new(raw_jpeg))
                picture.set_paintable(tex)
                if hint.get_visible():
                    hint.set_visible(False)
            except Exception:
                pass
            return False

        def poll_frames() -> None:
            last_len = -1
            last_head = b""
            while not stop_flag.is_set():
                try:
                    sep = "&" if "?" in frame_url else "?"
                    req_url = f"{frame_url}{sep}t={int(time.time() * 1000)}"
                    with urllib.request.urlopen(req_url, context=ssl_ctx, timeout=2.0) as resp:
                        if resp.status == 200:
                            data = resp.read()
                            if data.startswith(b"\xff\xd8\xff") and (
                                len(data) != last_len or data[:64] != last_head
                            ):
                                last_len = len(data)
                                last_head = data[:64]
                                GLib.idle_add(apply_jpeg, data)
                except Exception:
                    pass
                stop_flag.wait(0.18)

        threading.Thread(target=poll_frames, name="omalink-gtk-mirror", daemon=True).start()

    app.connect("activate", on_activate)
    return int(app.run([]))


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--gtk-mirror-viewer":
        raise SystemExit(_run_gtk_mirror_viewer())
