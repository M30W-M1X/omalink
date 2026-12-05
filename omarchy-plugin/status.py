#!/usr/bin/env python3
"""Helper CLI for the OmaLink Omarchy top-bar plugin."""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import shlex
import shutil
import socket
import ssl
import subprocess
import sys
import time
from urllib import error, request
from urllib.parse import quote

DEFAULT_PORT = 7842
SERVICE_UNIT = "omalink-bridge.service"
LEGACY_SERVICE_UNIT = "omarchy-wizard-bridge.service"
DEPLOYMENT_FILE = "deployment.json"
MAX_REPLY_STDIN_BYTES = 8192
MAX_REPLY_TEXT_CHARS = 4096
BRIDGE_INTEGRITY_FILES = (
    "manifest.json",
    "bridge/omarchy_wizard_bridge.py",
    "bridge/omarchy_audio.py",
    "bridge/omarchy_control.py",
    "bridge/omarchy_continuity.py",
    "bridge/omarchy_desktop.py",
    "bridge/omarchy_files.py",
    "bridge/omarchy_pty.py",
    "bridge/omarchy_sessions.py",
)


def get_config_dir() -> Path:
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else Path.home() / ".config"
    return base / "omalink"


def get_token_path() -> Path:
    return get_config_dir() / "token"


def get_cert_path() -> Path:
    return get_config_dir() / "cert.pem"


def read_token() -> str:
    p = get_token_path()
    if p.exists():
        return p.read_text(encoding="utf-8", errors="replace").strip()
    return ""


def read_cert_fingerprint() -> str:
    cert_path = get_cert_path()
    if not cert_path.is_file():
        return ""
    try:
        pem_lines = [
            ln.strip()
            for ln in cert_path.read_text(encoding="utf-8").splitlines()
            if ln.strip() and not ln.startswith("-----")
        ]
        der = base64.b64decode("".join(pem_lines))
        return hashlib.sha256(der).hexdigest()
    except Exception:
        return ""


def build_local_ssl_context() -> ssl.SSLContext | None:
    cert_path = get_cert_path()
    if not cert_path.is_file():
        return None
    try:
        ctx = ssl.create_default_context(cafile=str(cert_path))
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        return ctx
    except Exception:
        return None


def detect_lan_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("8.8.8.8", 80))
            return sock.getsockname()[0]
    except OSError:
        return "127.0.0.1"


def _local_request(
    port: int,
    path: str,
    token: str,
    *,
    method: str = "GET",
    payload: dict | None = None,
    timeout: float = 1.5,
) -> tuple[dict | None, bool]:
    """Query the local loopback bridge over strictly verified TLS (cert.pem), failing closed on TLS error."""
    ctx = build_local_ssl_context()
    if ctx is None:
        return None, False

    headers = {"Authorization": f"Bearer {token}"} if token else {}
    data: bytes | None = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")

    req = request.Request(
        f"https://127.0.0.1:{port}{path}",
        data=data,
        headers=headers,
        method=method,
    )
    try:
        with request.urlopen(req, timeout=timeout, context=ctx) as resp:
            raw = resp.read(256 * 1024).decode("utf-8", errors="replace")
            parsed = json.loads(raw)
            return (parsed if isinstance(parsed, dict) else None), True
    except (error.URLError, error.HTTPError, TimeoutError, json.JSONDecodeError, OSError, ssl.SSLError):
        return None, False


def service_unit_path(name: str = SERVICE_UNIT) -> Path:
    xdg = os.environ.get("XDG_CONFIG_HOME")
    base = Path(xdg) if xdg else Path.home() / ".config"
    return base / "systemd" / "user" / name


def get_deployment_path() -> Path:
    return get_config_dir() / DEPLOYMENT_FILE


def read_plugin_version() -> str:
    manifest_path = Path(__file__).resolve().parent.parent / "manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        return ""
    try:
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        return str(data.get("version", "")).strip() if isinstance(data, dict) else ""
    except Exception:
        return ""


def _sha256_file(path: Path) -> str:
    if path.is_symlink() or not path.is_file():
        return ""
    digest = hashlib.sha256()
    try:
        with path.open("rb") as handle:
            for chunk in iter(lambda: handle.read(65536), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return ""


def _extract_service_bridge_script(unit_path: Path) -> Path | None:
    if unit_path.is_symlink() or not unit_path.is_file():
        return None
    try:
        lines = unit_path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    in_service = False
    found_exec: Path | None = None
    for raw_line in lines:
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if line.startswith("[") and line.endswith("]"):
            in_service = line == "[Service]"
            continue
        if not in_service:
            continue
        if line.startswith(("ExecStartPre=", "ExecStartPost=", "ExecStopPost=", "LD_PRELOAD=")):
            return None
        if line.startswith("Environment=") and "PYTHONPATH" in line:
            return None
        if line.startswith("ExecStart="):
            exec_cmd = line.split("=", 1)[1].strip()
            try:
                parts = shlex.split(exec_cmd)
            except ValueError:
                return None
            if len(parts) < 2:
                return None
            if not Path(parts[0]).name.startswith("python"):
                return None
            if any(arg.startswith("--token") or arg == "--insecure-http" for arg in parts[2:]):
                return None
            script_path = Path(parts[1])
            if script_path.is_symlink() or not script_path.is_file():
                return None
            resolved = script_path.resolve()
            if resolved.name != "omarchy_wizard_bridge.py" or resolved.parent.name != "bridge":
                return None
            found_exec = resolved
    return found_exec


def verify_installed_deployment() -> tuple[bool, str]:
    """Verify that omalink-bridge.service points to an installer-verified deployment matching this plugin version."""
    plugin_version = read_plugin_version()
    if not plugin_version:
        return False, "Plugin manifest version missing"

    unit_path = service_unit_path(SERVICE_UNIT)
    service_script = _extract_service_bridge_script(unit_path)
    if service_script is None:
        return False, "Verified bridge service not installed — run install.sh"

    deploy_path = get_deployment_path()
    if deploy_path.is_symlink() or not deploy_path.is_file():
        return False, "Bridge deployment not verified — run install.sh"

    try:
        meta = json.loads(deploy_path.read_text(encoding="utf-8"))
    except Exception:
        return False, "Invalid bridge deployment metadata — re-run install.sh"

    if not isinstance(meta, dict) or meta.get("verified") is not True:
        return False, "Bridge deployment is unverified — run install.sh"

    deployed_version = str(meta.get("version", "")).strip()
    if deployed_version != plugin_version:
        return False, f"Bridge version mismatch ({deployed_version or 'unknown'} != {plugin_version}) — re-run install.sh"

    install_dir_raw = str(meta.get("install_dir", "")).strip()
    bridge_script_raw = str(meta.get("bridge_script", "")).strip()
    if not install_dir_raw or not bridge_script_raw:
        return False, "Incomplete bridge deployment metadata — re-run install.sh"

    install_dir = Path(install_dir_raw)
    if install_dir.is_symlink() or not install_dir.is_dir():
        return False, "Verified bridge directory missing — re-run install.sh"

    install_root = install_dir.resolve()
    expected_script = (install_root / "bridge" / "omarchy_wizard_bridge.py").resolve()
    if Path(bridge_script_raw).resolve() != expected_script or service_script != expected_script:
        return False, "Bridge service target does not match verified deployment — re-run install.sh"

    digests = meta.get("digests")
    if not isinstance(digests, dict):
        return False, "Bridge integrity digests missing — re-run install.sh"

    for rel in BRIDGE_INTEGRITY_FILES:
        expected_digest = digests.get(rel)
        if not isinstance(expected_digest, str) or len(expected_digest) != 64:
            return False, f"Missing integrity digest for {rel} — re-run install.sh"
        target = install_root / rel
        if target.is_symlink() or not target.is_file():
            return False, f"Missing verified bridge file {rel} — re-run install.sh"
        try:
            target.resolve().relative_to(install_root)
        except ValueError:
            return False, f"Invalid bridge file path {rel} — re-run install.sh"
        actual_digest = _sha256_file(target)
        if not actual_digest or not hmac.compare_digest(actual_digest, expected_digest.lower()):
            return False, f"Bridge integrity check failed for {rel} — re-run install.sh"

    try:
        deployed_manifest = json.loads((install_root / "manifest.json").read_text(encoding="utf-8"))
        if not isinstance(deployed_manifest, dict) or str(deployed_manifest.get("version", "")).strip() != plugin_version:
            return False, "Deployed manifest version mismatch — re-run install.sh"
    except Exception:
        return False, "Could not read deployed manifest — re-run install.sh"

    return True, ""


def read_reply_text_from_stdin(stream=None, max_bytes: int = MAX_REPLY_STDIN_BYTES) -> str:
    """Read a single bounded reply payload from stdin (JSON {"text": ...} or plain line)."""
    buf = stream if stream is not None else sys.stdin.buffer
    raw = buf.readline(max_bytes + 1)
    if not raw or len(raw) > max_bytes:
        return ""
    decoded = raw.decode("utf-8", errors="replace").strip()
    if not decoded:
        return ""
    if decoded.startswith("{"):
        try:
            parsed = json.loads(decoded)
        except json.JSONDecodeError:
            return ""
        if not isinstance(parsed, dict) or not isinstance(parsed.get("text"), str):
            return ""
        text = parsed["text"].strip()
    else:
        text = decoded
    if not text or len(text) > MAX_REPLY_TEXT_CHARS:
        return ""
    return text


def copy_to_clipboard(text: str) -> bool:
    if not text:
        return False
    for cmd in (["wl-copy"], ["xclip", "-selection", "clipboard"]):
        if shutil.which(cmd[0]):
            try:
                subprocess.run(cmd, input=text.encode("utf-8"), timeout=2, check=True)
                return True
            except Exception:
                pass
    return False


def _private_qr_path() -> Path:
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    base = Path(runtime) / "omalink" if runtime else get_config_dir()
    base.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(base, 0o700)
    except OSError:
        pass
    return base / "pair-qr.png"


def generate_qr_png(pair_uri: str) -> str:
    """Write pairing QR PNG into a private 0700 directory (0600 file), piping secret via stdin."""
    if not pair_uri or not shutil.which("qrencode"):
        return ""
    out_path = _private_qr_path()
    try:
        proc = subprocess.run(
            ["qrencode", "-o", "-", "-s", "6", "-m", "2"],
            input=pair_uri.encode("utf-8"),
            capture_output=True,
            check=True,
            timeout=3,
        )
        fd = os.open(str(out_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, proc.stdout)
        finally:
            os.close(fd)
        os.chmod(out_path, 0o600)
        return str(out_path)
    except Exception:
        return ""


def _build_local_pair_uri(port: int, token: str, use_tls: bool, tls_fp: str, ts_ip: str = "") -> str:
    lan_ip = detect_lan_ip()
    params = [
        f"host={quote(lan_ip)}",
        f"port={port}",
        f"token={quote(token)}",
        f"tls={'1' if use_tls else '0'}",
    ]
    if tls_fp:
        params.append(f"fp={quote(tls_fp)}")
    if ts_ip:
        params.append(f"ts={quote(ts_ip)}")
    return f"omalink://pair?{'&'.join(params)}"


def get_status(port: int) -> dict:
    token = read_token()
    lan_ip = detect_lan_ip()
    status_data, used_tls = _local_request(port, "/api/status", token)
    active = bool(status_data and status_data.get("ok"))
    is_tls = bool(status_data.get("tls", used_tls)) if status_data else used_tls
    scheme = "https" if is_tls else "http"
    pair_url = f"{scheme}://{lan_ip}:{port}"

    tasks: list[dict] = []
    if active:
        tasks_data, _ = _local_request(port, "/api/tasks", token)
        raw_tasks = tasks_data.get("tasks", []) if tasks_data else []
        if isinstance(raw_tasks, list):
            for item in raw_tasks[:4]:
                if not isinstance(item, dict):
                    continue
                tasks.append({
                    "id": str(item.get("id", ""))[:24],
                    "prompt": str(item.get("prompt", ""))[:120],
                    "agent": str(item.get("agent", "agy"))[:24],
                    "status": str(item.get("status", "running"))[:16],
                })

    phone = status_data.get("phone") if (status_data and isinstance(status_data.get("phone"), dict)) else {}
    active_call = status_data.get("active_call") if status_data else None
    replyable = status_data.get("replyable_notification") if status_data else None
    otp_notif = status_data.get("otp_notification") if status_data else None
    tls_fp = str(status_data.get("tls_fingerprint", "") or read_cert_fingerprint()) if status_data else ""
    ts_ip = str(status_data.get("tailscale_ip", "") or "") if status_data else ""
    qr_path = ""
    if active and token:
        pair_uri = _build_local_pair_uri(port, token, is_tls, tls_fp, ts_ip)
        qr_path = generate_qr_png(pair_uri)

    bridge_verified, verify_error = verify_installed_deployment()

    # Never emit raw secret token or pairUri containing token on stdout!
    return {
        "active": active,
        "bridgeVerified": bridge_verified,
        "bridgeVerifyError": verify_error,
        "tls": is_tls,
        "hasToken": bool(token),
        "pairUrl": pair_url,
        "qrPath": qr_path,
        "port": port,
        "defaultAgent": str(status_data.get("default_agent", "agy"))[:24] if status_data else "agy",
        "connectedClients": int(status_data.get("connected_clients", 0)) if status_data else 0,
        "runningTasks": int(status_data.get("running_tasks", 0)) if status_data else 0,
        "phoneName": str(phone.get("name", ""))[:32],
        "phoneClientId": str(phone.get("client_id", ""))[:64],
        "phoneBattery": phone.get("battery"),
        "phoneCharging": bool(phone.get("charging", False)),
        "phoneNetworkType": str(phone.get("network_type", ""))[:16],
        "phoneSignalBars": phone.get("signal_bars"),
        "phoneHotspotActive": bool(phone.get("hotspot_active", False)),
        "activeCall": active_call if isinstance(active_call, dict) else None,
        "replyable": replyable if isinstance(replyable, dict) else None,
        "otpNotification": otp_notif if isinstance(otp_notif, dict) else None,
        "recentTasks": tasks,
    }


def toggle_bridge(state: str, port: int) -> dict:
    if state == "on":
        verified, reason = verify_installed_deployment()
        if not verified:
            snap = get_status(port)
            snap["error"] = reason
            return snap
        if not shutil.which("systemctl"):
            snap = get_status(port)
            snap["error"] = "systemctl is required to start the verified bridge service"
            return snap

        if service_unit_path(LEGACY_SERVICE_UNIT).exists():
            subprocess.run(
                ["systemctl", "--user", "disable", "--now", LEGACY_SERVICE_UNIT],
                check=False,
                timeout=5,
            )
        subprocess.run(["systemctl", "--user", "start", SERVICE_UNIT], check=False, timeout=5)

        for _ in range(12):
            snap = get_status(port)
            if snap.get("active"):
                return snap
            time.sleep(0.3)
        return get_status(port)

    if shutil.which("systemctl"):
        for unit in (SERVICE_UNIT, LEGACY_SERVICE_UNIT):
            if service_unit_path(unit).exists():
                subprocess.run(["systemctl", "--user", "stop", unit], check=False, timeout=5)
    # Terminate only actual bridge Python processes owned by this UID (never broad pkill -f)
    my_uid = os.getuid()
    my_pid = os.getpid()
    for proc_dir in Path("/proc").iterdir():
        if not proc_dir.name.isdigit():
            continue
        pid = int(proc_dir.name)
        if pid <= 1 or pid == my_pid:
            continue
        try:
            if proc_dir.stat().st_uid != my_uid:
                continue
            cmdline = (proc_dir / "cmdline").read_bytes().split(b"\x00")
            if len(cmdline) >= 2 and cmdline[1].decode("utf-8", errors="ignore").endswith("/bridge/omarchy_wizard_bridge.py"):
                os.kill(pid, 15)
        except Exception:
            continue

    return get_status(port)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--toggle", choices=["on", "off"], default=None)
    parser.add_argument("--copy-url", action="store_true")
    parser.add_argument("--copy-token", action="store_true")
    parser.add_argument("--copy-otp", action="store_true")
    parser.add_argument("--copy-install-cmd", action="store_true")
    parser.add_argument("--ring", action="store_true")
    parser.add_argument("--send-clip", action="store_true")
    parser.add_argument("--send-file", default="")
    parser.add_argument("--handoff-to-phone", action="store_true")
    parser.add_argument("--call-action", choices=["accept", "decline"], default=None)
    parser.add_argument("--hotspot", action="store_true")
    parser.add_argument("--mirror-phone", action="store_true")
    parser.add_argument("--approve-prompt", default="")
    parser.add_argument("--target-client-id", default="")
    parser.add_argument("--target-device", default="")
    parser.add_argument("--reply-id", default="")
    parser.add_argument("--reply-stdin", action="store_true")
    args = parser.parse_args()

    token = read_token()

    if args.ring:
        res, _ = _local_request(
            args.port, "/api/continuity/ring", token, method="POST", payload={"duration": 12}, timeout=2.0
        )
        print(json.dumps({"action": "ring", "ok": bool(res and res.get("ok"))}))
        return

    if args.handoff_to_phone:
        if not args.target_client_id.strip():
            print(json.dumps({"action": "handoff", "ok": False}))
            return
        res, _ = _local_request(
            args.port,
            "/api/continuity/push-handoff",
            token,
            method="POST",
            payload={"target_client_id": args.target_client_id.strip()},
            timeout=2.5,
        )
        print(json.dumps({"action": "handoff", "ok": bool(res and res.get("ok"))}))
        return

    if args.call_action:
        call_payload: dict = {"action": args.call_action}
        if args.target_client_id.strip():
            call_payload["target_client_id"] = args.target_client_id.strip()
        res, _ = _local_request(
            args.port,
            "/api/continuity/call-action",
            token,
            method="POST",
            payload=call_payload,
            timeout=2.0,
        )
        print(json.dumps({"action": "call", "callAction": args.call_action, "ok": bool(res and res.get("ok"))}))
        return

    if args.hotspot:
        hs_payload: dict = {"enable": True}
        if args.target_client_id.strip():
            hs_payload["target_client_id"] = args.target_client_id.strip()
        res, _ = _local_request(
            args.port,
            "/api/continuity/hotspot",
            token,
            method="POST",
            payload=hs_payload,
            timeout=2.0,
        )
        print(json.dumps({"action": "hotspot", "ok": bool(res and res.get("ok"))}))
        return

    if args.mirror_phone:
        mir_payload: dict = {}
        if args.target_client_id.strip():
            mir_payload["target_client_id"] = args.target_client_id.strip()
        res, _ = _local_request(
            args.port,
            "/api/continuity/mirror-phone",
            token,
            method="POST",
            payload=mir_payload,
            timeout=3.0,
        )
        print(json.dumps({"action": "mirror_phone", "ok": bool(res and res.get("ok"))}))
        return

    if args.send_clip:
        if not args.target_client_id.strip():
            print(json.dumps({"action": "send_clip", "ok": False}))
            return
        res, _ = _local_request(
            args.port,
            "/api/continuity/push-clipboard",
            token,
            method="POST",
            payload={
                "target_client_id": args.target_client_id.strip(),
                "target_device": args.target_device,
            },
            timeout=2.0,
        )
        print(json.dumps({"action": "send_clip", "ok": bool(res and res.get("ok"))}))
        return

    if args.reply_id or args.reply_stdin:
        reply_id = args.reply_id.strip()
        reply_text = read_reply_text_from_stdin() if (reply_id and args.reply_stdin) else ""
        if not reply_id or not reply_text:
            print(json.dumps({"action": "reply", "ok": False}))
            return
        res, _ = _local_request(
            args.port,
            "/api/continuity/reply",
            token,
            method="POST",
            payload={"reply_id": reply_id, "text": reply_text},
            timeout=2.0,
        )
        print(json.dumps({"action": "reply", "ok": bool(res and res.get("ok"))}))
        return

    if args.copy_url:
        status_data, used_tls = _local_request(args.port, "/api/status", token)
        is_tls = bool(status_data.get("tls", used_tls)) if status_data else get_cert_path().is_file()
        scheme = "https" if is_tls else "http"
        ok = copy_to_clipboard(f"{scheme}://{detect_lan_ip()}:{args.port}")
        print(json.dumps({"copied": "url" if ok else ""}))
        return

    if args.copy_token:
        ok = copy_to_clipboard(token)
        print(json.dumps({"copied": "token" if ok else ""}))
        return

    if args.copy_otp:
        status_data, _ = _local_request(args.port, "/api/status", token)
        otp = status_data.get("otp_notification") if isinstance(status_data, dict) else None
        code = str(otp.get("code", "")).strip() if isinstance(otp, dict) else ""
        ok = copy_to_clipboard(code) if code else False
        print(json.dumps({"copied": "otp" if ok else ""}))
        return

    if args.copy_install_cmd:
        cmd = "~/.config/omarchy/plugins/omalink.panel/install.sh --no-plugin --no-restart-shell"
        ok = copy_to_clipboard(cmd)
        print(json.dumps({"copied": "install_cmd" if ok else ""}))
        return

    if args.approve_prompt:
        res, _ = _local_request(
            args.port,
            "/api/security/challenge",
            token,
            method="POST",
            payload={"title": "Omarchy Approval", "subtitle": args.approve_prompt[:160], "ttl": 30},
            timeout=3.0,
        )
        nonce = str(res.get("nonce", "")).strip() if isinstance(res, dict) else ""
        if not nonce:
            print(json.dumps({"action": "approve", "ok": False, "status": "unavailable"}))
            sys.exit(1)
        deadline = time.monotonic() + 30.0
        final_status = "expired"
        while time.monotonic() < deadline:
            poll, _ = _local_request(args.port, f"/api/security/challenge/{quote(nonce)}", token, timeout=2.0)
            st = str(poll.get("status", "")).strip() if isinstance(poll, dict) else ""
            if st in {"approved", "denied", "expired"}:
                final_status = st
                break
            time.sleep(0.35)
        approved = final_status == "approved"
        print(json.dumps({"action": "approve", "ok": approved, "status": final_status}))
        sys.exit(0 if approved else 1)

    if args.send_file:
        payload = {"path": os.path.abspath(os.path.expanduser(args.send_file))}
        if args.target_client_id.strip():
            payload["target_client_id"] = args.target_client_id.strip()
        res, _ = _local_request(
            args.port,
            "/api/continuity/push-file",
            token,
            method="POST",
            payload=payload,
            timeout=3.0,
        )
        print(json.dumps({"action": "send_file", "ok": bool(res and res.get("ok"))}))
        return

    if args.toggle:
        print(json.dumps(toggle_bridge(args.toggle, args.port)))
        return

    print(json.dumps(get_status(args.port)))


if __name__ == "__main__":
    main()
