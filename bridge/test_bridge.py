#!/usr/bin/env python3
"""Unit and integration tests for Omarchy Wizard Bridge."""

from __future__ import annotations

import asyncio
import base64
import json
import os
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from urllib import error, request
from urllib.parse import quote

import omarchy_continuity
import omarchy_control
import omarchy_desktop
import omarchy_files
from omarchy_wizard_bridge import (
    OmarchyWizardBridge,
    build_agent_command,
    generate_pairing_token,
    load_or_create_token,
    parse_agent_output_line,
)


def _http_json(url: str, method: str = "GET", token: str | None = None, body: dict | None = None) -> tuple[int, dict]:
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = request.Request(url, data=data, headers=headers, method=method)
    try:
        with request.urlopen(req, timeout=5) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except error.HTTPError as exc:
        with exc:
            return exc.code, json.loads(exc.read().decode("utf-8"))


async def _ws_read_frame(reader: asyncio.StreamReader) -> tuple[int, bytes]:
    b1, b2 = await reader.readexactly(2)
    opcode = b1 & 0x0F
    length = b2 & 0x7F
    if length == 126:
        length = struct.unpack("!H", await reader.readexactly(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", await reader.readexactly(8))[0]
    payload = await reader.readexactly(length)
    return opcode, payload


async def _ws_send_masked_text(writer: asyncio.StreamWriter, text: str) -> None:
    payload = text.encode("utf-8")
    mask = b"\x12\x34\x56\x78"
    header = bytearray([0x81])
    length = len(payload)
    if length < 126:
        header.append(0x80 | length)
    elif length < 65536:
        header.append(0x80 | 126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(0x80 | 127)
        header.extend(struct.pack("!Q", length))
    masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
    writer.write(bytes(header) + mask + masked)
    await writer.drain()


class BridgeTests(unittest.TestCase):
    def test_command_builders(self) -> None:
        agy_cmd = build_agent_command("agy", "Fix bug", mode="plan", effort="high", conversation_id="abc")
        self.assertEqual(agy_cmd[:3], ["agy", "--output-format", "stream-json"])
        self.assertIn("--mode", agy_cmd)
        self.assertIn("plan", agy_cmd)
        self.assertIn("--conversation", agy_cmd)
        self.assertEqual(agy_cmd[-2:], ["-p", "Fix bug"])

        claude_cmd = build_agent_command("claude", "Hello", mode="accept-edits")
        self.assertIn("acceptEdits", claude_cmd)
        self.assertEqual(claude_cmd[-1], "Hello")

        kimi_cmd = build_agent_command("kimi", "Hello")
        self.assertEqual(kimi_cmd[-2:], ["-p", "Hello"])

    def test_parse_agent_output_line(self) -> None:
        ev = parse_agent_output_line(
            '{"type":"assistant","conversation_id":"c-123","message":"Casting spell"}'
        )
        self.assertEqual(ev["kind"], "assistant")
        self.assertEqual(ev["conversation_id"], "c-123")
        self.assertEqual(ev["text"], "Casting spell")

        agy_delta = parse_agent_output_line(
            '{"event":"step_update","step_update":{"conversation_id":"agy-1","step_type":"agent_response","text_delta":"Hello wizard"}}'
        )
        self.assertEqual(agy_delta["kind"], "step_update")
        self.assertEqual(agy_delta["conversation_id"], "agy-1")
        self.assertEqual(agy_delta["text"], "Hello wizard")

        agy_result = parse_agent_output_line(
            '{"event":"result","result":{"conversation_id":"agy-1","status":"SUCCESS","response":"Done casting"}}'
        )
        self.assertEqual(agy_result["kind"], "result")
        self.assertEqual(agy_result["conversation_id"], "agy-1")
        self.assertEqual(agy_result["text"], "Done casting")

        plain = parse_agent_output_line("plain log line", stream="stderr")
        self.assertEqual(plain["kind"], "stderr")
        self.assertEqual(plain["text"], "plain log line")

    def test_http_and_websocket_task_lifecycle(self) -> None:
        asyncio.run(self._run_lifecycle_test())

    async def _run_lifecycle_test(self) -> None:
        bridge = OmarchyWizardBridge(
            host="127.0.0.1", port=0, token="secret-wizard-token", allow_mock=True
        )
        await bridge.start()
        port = bridge.bound_port
        try:
            # Unauthorized rejected
            code, _ = await asyncio.to_thread(
                _http_json, f"http://127.0.0.1:{port}/api/status", "GET", "wrong-token"
            )
            self.assertEqual(code, 401)

            # Status works with token
            code, status_data = await asyncio.to_thread(
                _http_json, f"http://127.0.0.1:{port}/api/status", "GET", "secret-wizard-token"
            )
            self.assertEqual(code, 200)
            self.assertTrue(status_data["ok"])
            self.assertIn("default_agent", status_data)
            self.assertNotIn("pair_uri", status_data)

            # Connect WebSocket client via Authorization header
            ws_reader, ws_writer = await asyncio.open_connection("127.0.0.1", port)
            ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
            handshake = (
                "GET /ws HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{port}\r\n"
                "Authorization: Bearer secret-wizard-token\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {ws_key}\r\n"
                "Sec-WebSocket-Version: 13\r\n\r\n"
            )
            ws_writer.write(handshake.encode("ascii"))
            await ws_writer.drain()
            raw_resp = await ws_reader.readuntil(b"\r\n\r\n")
            self.assertIn(b"101 Switching Protocols", raw_resp)

            _, hello_bytes = await _ws_read_frame(ws_reader)
            hello_msg = json.loads(hello_bytes.decode("utf-8"))
            self.assertEqual(hello_msg["type"], "hello")

            # Launch mock agent task
            code, created = await asyncio.to_thread(
                _http_json,
                f"http://127.0.0.1:{port}/api/tasks",
                "POST",
                "secret-wizard-token",
                {"prompt": "Summon tests", "agent": "mock"},
            )
            self.assertEqual(code, 201)
            task_id = created["task"]["id"]

            seen_types: list[str] = []
            for _ in range(10):
                _, frame_bytes = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                msg = json.loads(frame_bytes.decode("utf-8"))
                seen_types.append(msg["type"])
                if msg["type"] == "task.completed":
                    self.assertEqual(msg["data"]["id"], task_id)
                    self.assertIn("Spell completed for: Summon tests", msg["data"]["summary"])
                    break

            self.assertIn("task.started", seen_types)
            self.assertIn("task.event", seen_types)
            self.assertIn("task.completed", seen_types)

            # Test task cancellation via HTTP
            sleep_task = await bridge.start_task(prompt="Long spell", agent="mock")
            code, cancel_resp = await asyncio.to_thread(
                _http_json,
                f"http://127.0.0.1:{port}/api/tasks/{sleep_task.id}/cancel",
                "POST",
                "secret-wizard-token",
                {},
            )
            self.assertEqual(code, 200)
            self.assertEqual(cancel_resp["task"]["status"], "cancelled")

            ws_writer.close()
            await ws_writer.wait_closed()
        finally:
            await bridge.stop()

    def test_generated_token_is_strong_and_rotates_legacy_weak_tokens(self) -> None:
        token = generate_pairing_token()
        self.assertGreaterEqual(len(token), 32)
        self.assertFalse(token.isdigit())

        with tempfile.TemporaryDirectory() as tmpdir:
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": tmpdir}, clear=False):
                os.environ.pop("OMARCHY_WIZARD_TOKEN", None)
                os.environ.pop("OMALINK_TOKEN", None)
                created = load_or_create_token()
                self.assertGreaterEqual(len(created), 32)
                self.assertFalse(created.isdigit())
                token_path = Path(tmpdir) / "omalink" / "token"
                self.assertEqual(token_path.read_text(encoding="utf-8").strip(), created)
                self.assertEqual(os.stat(token_path).st_mode & 0o777, 0o600)
                self.assertEqual(load_or_create_token(), created)

                # A legacy weak 5-digit PIN must be auto-rotated to a strong token
                token_path.write_text("12345\n", encoding="utf-8")
                rotated = load_or_create_token()
                self.assertNotEqual(rotated, "12345")
                self.assertGreaterEqual(len(rotated), 32)

    def test_system_state_and_action_endpoints(self) -> None:
        asyncio.run(self._run_control_and_files_test())

    async def _run_control_and_files_test(self) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="12345")
        await bridge.start()
        port = bridge.bound_port
        try:
            with mock.patch.object(
                omarchy_control,
                "read_system_state_sync",
                return_value={
                    "hostname": "kitsune",
                    "os_version": "4.5.0-3",
                    "uptime_seconds": 120,
                    "cpu_percent": 12.0,
                    "load_avg": "0.42",
                    "memory": {"used_gb": 8.0, "total_gb": 32.0, "percent": 25.0},
                    "battery": {"present": False, "percent": 0, "status": "none"},
                    "audio": {"volume": 40, "muted": False, "mic_muted": False, "default_sink": "usb", "sinks": [], "player": {"available": False, "status": "Stopped", "title": "", "artist": ""}},
                    "brightness": {"available": False, "percent": 0},
                    "hyprland": {"workspaces": [], "active_window": {"title": "", "class": "", "address": ""}},
                    "toggles": {"nightlight": False, "stay_awake": False, "bar_hidden": False, "screensaver_off": False, "animations_off": False},
                    "theme": {"current": "Everforest", "themes": ["Everforest", "Catppuccin"]},
                    "security": {"passwordless_sudo": False, "bluetooth_powered": True, "tailscale_active": False},
                },
            ):
                code, state = await asyncio.to_thread(
                    _http_json, f"http://127.0.0.1:{port}/api/system/state", "GET", "12345"
                )
                self.assertEqual(code, 200)
                self.assertEqual(state["hostname"], "kitsune")
                self.assertEqual(state["theme"]["current"], "Everforest")

            # Unknown actions must fail cleanly with 400
            code, err = await asyncio.to_thread(
                _http_json,
                f"http://127.0.0.1:{port}/api/system/action",
                "POST",
                "12345",
                {"action": "rm.rf.everything"},
            )
            self.assertEqual(code, 400)
            self.assertFalse(err["ok"])

            # Remote file explorer roundtrip in isolated temp directory
            with tempfile.TemporaryDirectory() as tmpdir:
                sample = Path(tmpdir) / "notes.txt"
                sample.write_text("arcane runes\nline 2\n", encoding="utf-8")

                code, listing = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/files/list?path={quote(tmpdir)}",
                    "GET",
                    "12345",
                )
                self.assertEqual(code, 200)
                self.assertEqual(len(listing["entries"]), 1)
                self.assertEqual(listing["entries"][0]["name"], "notes.txt")

                code, preview = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/files/read?path={quote(str(sample))}",
                    "GET",
                    "12345",
                )
                self.assertEqual(code, 200)
                self.assertFalse(preview["is_binary"])
                self.assertIn("arcane runes", preview["content"])

                code, mk = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/files/mkdir",
                    "POST",
                    "12345",
                    {"parent": tmpdir, "name": "spells"},
                )
                self.assertEqual(code, 201)
                self.assertTrue(mk["entry"]["is_dir"])

                code, ren = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/files/rename",
                    "POST",
                    "12345",
                    {"path": str(sample), "new_name": "scroll.txt"},
                )
                self.assertEqual(code, 200)
                self.assertEqual(ren["entry"]["name"], "scroll.txt")
        finally:
            await bridge.stop()

    def test_mpris_media_discovery_and_selection(self) -> None:
        buses = [
            "org.mpris.MediaPlayer2.firefox.instance_1_2",
            "org.mpris.MediaPlayer2.spotify",
        ]

        def fake_prop(bus: str, iface: str, prop: str):
            data = {
                ("org.mpris.MediaPlayer2.firefox.instance_1_2", "Identity"): "Firefox",
                ("org.mpris.MediaPlayer2.firefox.instance_1_2", "PlaybackStatus"): "Paused",
                ("org.mpris.MediaPlayer2.firefox.instance_1_2", "Metadata"): {
                    "xesam:title": {"type": "s", "data": "Lo-Fi Stream"},
                    "xesam:artist": {"type": "as", "data": ["Stream"]},
                },
                ("org.mpris.MediaPlayer2.spotify", "Identity"): "Spotify",
                ("org.mpris.MediaPlayer2.spotify", "PlaybackStatus"): "Playing",
                ("org.mpris.MediaPlayer2.spotify", "Metadata"): {
                    "xesam:title": {"type": "s", "data": "Arcane Waves"},
                    "xesam:artist": {"type": "as", "data": ["Wizard"]},
                    "xesam:album": {"type": "s", "data": "Omarchy"},
                },
                ("org.mpris.MediaPlayer2.spotify", "Shuffle"): True,
                ("org.mpris.MediaPlayer2.spotify", "LoopStatus"): "Playlist",
            }
            return data.get((bus, prop))

        omarchy_control._SELECTED_MEDIA_BUS = ""
        with mock.patch.object(omarchy_control, "_list_mpris_buses", return_value=buses):
            with mock.patch.object(omarchy_control, "_busctl_get_prop", side_effect=fake_prop):
                primary, players = omarchy_control._read_media_players()
                self.assertEqual(len(players), 2)
                # Active Playing player (Spotify) should be preferred over Paused Firefox
                self.assertEqual(primary["identity"], "Spotify")
                self.assertEqual(primary["title"], "Arcane Waves")
                self.assertTrue(primary["shuffle"])

                ok, msg = omarchy_control._dispatch_media_action(
                    "media.select_player",
                    {"bus_name": "org.mpris.MediaPlayer2.firefox.instance_1_2"},
                )
                self.assertTrue(ok)
                self.assertIn("Firefox", msg)
                primary2, _ = omarchy_control._read_media_players()
                self.assertEqual(primary2["identity"], "Firefox")

    def test_terminal_websocket_pty_roundtrip(self) -> None:
        asyncio.run(self._run_terminal_pty_test())

    async def _run_terminal_pty_test(self) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="term-token")
        await bridge.start()
        port = bridge.bound_port
        try:
            with tempfile.TemporaryDirectory() as tmpdir:
                # Reject unauthorized terminal connection
                r_bad, w_bad = await asyncio.open_connection("127.0.0.1", port)
                key = base64.b64encode(os.urandom(16)).decode("ascii")
                bad_req = (
                    "GET /ws/terminal?token=wrong HTTP/1.1\r\n"
                    f"Host: 127.0.0.1:{port}\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {key}\r\n"
                    "Sec-WebSocket-Version: 13\r\n\r\n"
                )
                w_bad.write(bad_req.encode("ascii"))
                await w_bad.drain()
                status_line = (await r_bad.readline()).decode("ascii")
                self.assertIn("401", status_line)
                w_bad.close()
                await w_bad.wait_closed()

                # Connect authenticated terminal WebSocket via Authorization header
                ws_reader, ws_writer = await asyncio.open_connection("127.0.0.1", port)
                ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
                req = (
                    f"GET /ws/terminal?cols=100&rows=30&cwd={quote(tmpdir)} HTTP/1.1\r\n"
                    f"Host: 127.0.0.1:{port}\r\n"
                    "Authorization: Bearer term-token\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {ws_key}\r\n"
                    "Sec-WebSocket-Version: 13\r\n\r\n"
                )
                ws_writer.write(req.encode("ascii"))
                await ws_writer.drain()
                handshake = await ws_reader.readuntil(b"\r\n\r\n")
                self.assertIn(b"101 Switching Protocols", handshake)

                _, ready_raw = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                ready = json.loads(ready_raw.decode("utf-8"))
                self.assertEqual(ready["type"], "ready")
                self.assertEqual(ready["cols"], 100)
                self.assertEqual(ready["rows"], 30)
                self.assertEqual(ready["cwd"], str(Path(tmpdir).resolve()))

                await _ws_send_masked_text(
                    ws_writer, json.dumps({"type": "resize", "cols": 120, "rows": 40})
                )
                await _ws_send_masked_text(
                    ws_writer,
                    json.dumps({"type": "input", "data": "pwd && echo PTY_OK_42 && exit\n"}),
                )

                output_chunks: list[str] = []
                exit_code = None
                for _ in range(80):
                    opcode, raw = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                    if opcode == 0x8:
                        break
                    if opcode != 0x1:
                        continue
                    msg = json.loads(raw.decode("utf-8"))
                    if msg.get("type") == "output":
                        output_chunks.append(msg["data"])
                    elif msg.get("type") == "exit":
                        exit_code = msg.get("code")
                        break

                combined = "".join(output_chunks)
                self.assertIn("PTY_OK_42", combined)
                self.assertIn(str(Path(tmpdir).resolve()), combined)
                self.assertEqual(exit_code, 0)

                ws_writer.close()
                await ws_writer.wait_closed()
        finally:
            await bridge.stop()

    def test_desktop_coordinate_mapping_and_ws_stream(self) -> None:
        monitors = [
            {"name": "DP-1", "width": 5120, "height": 1440, "x": 0, "y": 0, "focused": True},
            {"name": "HDMI-A-1", "width": 1920, "height": 1080, "x": 5120, "y": 0, "focused": False},
        ]
        ax, ay, ew, eh = omarchy_desktop.map_normalized_point(0.5, 0.5, monitors, "DP-1")
        self.assertEqual((ew, eh), (7040, 1440))
        self.assertAlmostEqual(ax, 2560, delta=1)
        self.assertAlmostEqual(ay, 720, delta=1)

        bx, by, _, _ = omarchy_desktop.map_normalized_point(0.0, 1.0, monitors, "HDMI-A-1")
        self.assertEqual(bx, 5120)
        self.assertAlmostEqual(by, 1079, delta=1)

        asyncio.run(self._run_desktop_ws_test())

    async def _run_desktop_ws_test(self) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="desk-token")
        await bridge.start()
        port = bridge.bound_port
        fake_jpeg = b"\xff\xd8\xff\xe0FAKEJPEG"
        try:
            with (
                mock.patch.object(
                    omarchy_desktop,
                    "read_monitors_and_workspaces_sync",
                    return_value={
                        "monitors": [{"name": "DP-1", "width": 5120, "height": 1440, "x": 0, "y": 0, "focused": True}],
                        "workspaces": [{"id": 1, "name": "1", "windows": 2}],
                    },
                ),
                mock.patch.object(
                    omarchy_desktop.WaylandVirtualPointer,
                    "connect",
                    return_value=False,
                ),
                mock.patch.object(
                    omarchy_desktop,
                    "capture_frame_jpeg",
                    new=mock.AsyncMock(return_value=fake_jpeg),
                ),
            ):
                ws_reader, ws_writer = await asyncio.open_connection("127.0.0.1", port)
                ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
                req = (
                    f"GET /ws/desktop?scale=0.35&quality=60&fps=4 HTTP/1.1\r\n"
                    f"Host: 127.0.0.1:{port}\r\n"
                    "Authorization: Bearer desk-token\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {ws_key}\r\n"
                    "Sec-WebSocket-Version: 13\r\n\r\n"
                )
                ws_writer.write(req.encode("ascii"))
                await ws_writer.drain()
                handshake = await ws_reader.readuntil(b"\r\n\r\n")
                self.assertIn(b"101 Switching Protocols", handshake)

                op1, ready_raw = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                self.assertEqual(op1, 0x1)
                ready = json.loads(ready_raw.decode("utf-8"))
                self.assertEqual(ready["type"], "ready")
                self.assertEqual(ready["monitor"]["name"], "DP-1")

                op2, bin_frame = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                self.assertEqual(op2, 0x2)
                self.assertEqual(bin_frame, fake_jpeg)

                await _ws_send_masked_text(ws_writer, json.dumps({"type": "ping"}))
                op3, pong_raw = await asyncio.wait_for(_ws_read_frame(ws_reader), timeout=5.0)
                self.assertEqual(op3, 0x1)
                self.assertEqual(json.loads(pong_raw.decode("utf-8"))["type"], "pong")

                ws_writer.close()
                await ws_writer.wait_closed()
        finally:
            await bridge.stop()

    def test_continuity_notify_clipboard_and_handoff(self) -> None:
        self.assertEqual(
            omarchy_continuity.extract_first_url("Check this article https://archlinux.org/packages/!"),
            "https://archlinux.org/packages/",
        )
        self.assertEqual(
            omarchy_continuity.resolve_app_key(package_name="com.android.chrome"),
            "browser",
        )
        self.assertEqual(
            omarchy_continuity.resolve_app_key(package_name="com.spotify.music"),
            "spotify",
        )
        asyncio.run(self._run_continuity_http_test())

    async def _run_continuity_http_test(self) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="cont-token")
        await bridge.start()
        port = bridge.bound_port
        try:
            with (
                mock.patch.object(omarchy_continuity.shutil, "which", return_value="/usr/bin/true"),
                mock.patch.object(omarchy_continuity, "_spawn_detached", return_value=True) as mock_spawn,
                mock.patch.object(
                    omarchy_continuity,
                    "set_clipboard_sync",
                    return_value={"ok": True, "length": 11, "preview": "hello world", "message": "ok"},
                ),
                mock.patch.object(
                    omarchy_continuity,
                    "get_clipboard_sync",
                    return_value={"ok": True, "text": "from-desktop", "empty": False},
                ),
            ):
                # Phone notification / incoming call relay
                code, notif_resp = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/notify",
                    "POST",
                    "cont-token",
                    {
                        "title": "Alice",
                        "body": "Hey, are you free?",
                        "app_name": "Messages",
                        "category": "message",
                    },
                )
                self.assertEqual(code, 200)
                self.assertTrue(notif_resp["ok"])
                self.assertEqual(notif_resp["entry"]["category"], "message")

                code, call_resp = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/notify",
                    "POST",
                    "cont-token",
                    {"caller": "Mom", "category": "call"},
                )
                self.assertEqual(code, 200)
                self.assertEqual(call_resp["entry"]["urgency"], "critical")
                self.assertIn("Incoming Call: Mom", call_resp["entry"]["title"])

                # Clipboard set & get
                code, clip_set = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/clipboard",
                    "POST",
                    "cont-token",
                    {"text": "hello world"},
                )
                self.assertEqual(code, 200)
                self.assertEqual(clip_set["preview"], "hello world")

                code, clip_get = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/clipboard",
                    "GET",
                    "cont-token",
                )
                self.assertEqual(code, 200)
                self.assertEqual(clip_get["text"], "from-desktop")

                # Continue from Chrome URL
                code, handoff_resp = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/handoff",
                    "POST",
                    "cont-token",
                    {
                        "text": "Cool doc https://wiki.archlinux.org",
                        "subject": "Arch Wiki",
                        "package_name": "com.android.chrome",
                    },
                )
                self.assertEqual(code, 200)
                self.assertTrue(handoff_resp["ok"])
                self.assertEqual(handoff_resp["url"], "https://wiki.archlinux.org")
                self.assertTrue(mock_spawn.called)
        finally:
            await bridge.stop()

    def test_theme_palette_parsing_and_endpoint(self) -> None:
        self.assertEqual(omarchy_control.theme_slug_from_name("Catppuccin Latte"), "catppuccin-latte")
        self.assertEqual(omarchy_control.theme_display_name("catppuccin-latte"), "Catppuccin Latte")

        with tempfile.TemporaryDirectory() as tmpdir:
            theme_dir = Path(tmpdir) / ".local" / "state" / "omarchy" / "current" / "theme"
            theme_dir.mkdir(parents=True)
            (theme_dir.parent / "theme.name").write_text("catppuccin-latte\n", encoding="utf-8")
            (theme_dir.parent / "theme.generation").write_text("gen-42\n", encoding="utf-8")
            (theme_dir / "colors.toml").write_text(
                'mode = "light"\naccent = "#1e66f5"\nbackground = "#eff1f5"\nforeground = "#4c4f69"\n',
                encoding="utf-8",
            )
            with mock.patch.object(omarchy_control.Path, "home", return_value=Path(tmpdir)):
                palette = omarchy_control.read_theme_palette_sync()
                self.assertEqual(palette["slug"], "catppuccin-latte")
                self.assertEqual(palette["name"], "Catppuccin Latte")
                self.assertEqual(palette["mode"], "light")
                self.assertEqual(palette["generation"], "gen-42")
                self.assertEqual(palette["colors"]["accent"], "#1e66f5")
                self.assertEqual(palette["colors"]["background"], "#eff1f5")

                asyncio.run(self._run_theme_endpoint_test(palette))

    async def _run_theme_endpoint_test(self, expected: dict) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="theme-tok")
        await bridge.start()
        port = bridge.bound_port
        try:
            code, resp = await asyncio.to_thread(
                _http_json,
                f"http://127.0.0.1:{port}/api/theme/current",
                "GET",
                "theme-tok",
            )
            self.assertEqual(code, 200)
            self.assertEqual(resp["slug"], expected["slug"])
            self.assertEqual(resp["colors"]["accent"], "#1e66f5")
        finally:
            await bridge.stop()

    def test_v2_file_transfer_reply_ring_pairing_and_usage(self) -> None:
        asyncio.run(self._run_v2_endpoints_test())

    async def _run_v2_endpoints_test(self) -> None:
        bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="v2-tok")
        await bridge.start()
        port = bridge.bound_port
        try:
            with tempfile.TemporaryDirectory() as tmpdir:
                # 1. File upload & download roundtrip
                raw = b"Hello Omarchy AirDrop 2.0!"
                code, up = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/files/upload",
                    "POST",
                    "v2-tok",
                    {
                        "filename": "note.bin",
                        "data_base64": base64.b64encode(raw).decode("ascii"),
                        "dir": tmpdir,
                    },
                )
                self.assertEqual(code, 201)
                self.assertTrue(up["ok"])
                uploaded_path = up["path"]
                self.assertTrue(Path(uploaded_path).is_file())

                def _download(url: str) -> bytes:
                    req = request.Request(url, headers={"Authorization": "Bearer v2-tok"})
                    with request.urlopen(req, timeout=5) as r:
                        return r.read()

                dl = await asyncio.to_thread(
                    _download,
                    f"http://127.0.0.1:{port}/api/files/download?path={quote(uploaded_path)}",
                )
                self.assertEqual(dl, raw)

                # 2. Phone battery telemetry + Find My Phone ring + inline reply
                code, dev = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/device",
                    "POST",
                    "v2-tok",
                    {"name": "Pixel 9", "battery": 88, "charging": True},
                )
                self.assertEqual(code, 200)
                self.assertEqual(dev["phone"]["battery"], 88)
                self.assertTrue(dev["phone"]["charging"])

                code, ring = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/ring",
                    "POST",
                    "v2-tok",
                    {"duration": 10},
                )
                self.assertEqual(code, 200)
                self.assertTrue(ring["ok"])

                code, rep = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/reply",
                    "POST",
                    "v2-tok",
                    {"reply_id": "msg-1", "text": "On my way!"},
                )
                self.assertEqual(code, 200)
                self.assertTrue(rep["ok"])

                # 3. Pairing info + URI
                code, pair = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/pairing/info",
                    "GET",
                    "v2-tok",
                )
                self.assertEqual(code, 200)
                self.assertTrue(pair["pair_uri"].startswith("omalink://pair?"))
                self.assertIn("token=v2-tok", pair["pair_uri"])

                # 4. Agent usage endpoint
                with mock.patch.object(
                    omarchy_control,
                    "read_agents_usage_sync",
                    return_value=[{"id": "agy", "name": "Antigravity", "today_prompts": 5, "limits": []}],
                ):
                    code, usage = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/agents/usage",
                        "GET",
                        "v2-tok",
                    )
                    self.assertEqual(code, 200)
                    self.assertEqual(usage["agents"][0]["id"], "agy")
        finally:
            await bridge.stop()

    def test_sessions_discovery_transcript_and_pending_question(self) -> None:
        import sqlite3
        import omarchy_sessions

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            db_path = root / "conversation_summaries.db"
            conn = sqlite3.connect(str(db_path))
            conn.execute(
                """
                CREATE TABLE conversation_summaries (
                    conversation_id text PRIMARY KEY,
                    title text NOT NULL DEFAULT "",
                    preview text NOT NULL DEFAULT "",
                    step_count integer NOT NULL DEFAULT 0,
                    last_modified_time text NOT NULL,
                    workspace_uris text NOT NULL,
                    status text NOT NULL DEFAULT "",
                    parent_conversation_id text NOT NULL DEFAULT "",
                    not_fully_idle integer NOT NULL DEFAULT 0,
                    killed integer NOT NULL DEFAULT 0
                )
                """
            )
            conn.execute(
                """
                INSERT INTO conversation_summaries VALUES (
                    'sess-123', 'Build OmaLink Plugin', 'Ready to ship?', 4,
                    '2026-11-19 03:00:00+00:00', '["file:///home/omarchy/Projects/omalink"]',
                    'CASCADE_RUN_STATUS_WAITING_FOR_USER', '', 1, 0
                )
                """
            )
            conn.commit()
            conn.close()

            log_dir = root / "brain" / "sess-123" / ".system_generated" / "logs"
            log_dir.mkdir(parents=True)
            lines = [
                json.dumps({
                    "step_index": 1,
                    "source": "USER_EXPLICIT",
                    "type": "USER_INPUT",
                    "status": "DONE",
                    "created_at": "2026-11-19T02:59:00Z",
                    "content": "Build the plugin and ask me before publishing",
                }),
                json.dumps({
                    "step_index": 2,
                    "source": "MODEL",
                    "type": "PLANNER_RESPONSE",
                    "status": "DONE",
                    "created_at": "2026-11-19T03:00:00Z",
                    "content": "",
                    "tool_calls": [
                        {
                            "name": "ask_question",
                            "args": {
                                "questions": json.dumps([
                                    {
                                        "question": "Publish v3.1.0 now?",
                                        "options": ["Yes, ship it", "Wait"],
                                        "is_multi_select": False,
                                    }
                                ])
                            },
                        }
                    ],
                }),
            ]
            (log_dir / "transcript.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")

            sessions = omarchy_sessions.discover_sessions(limit=5, agy_root=root, claude_root=root / "none")
            self.assertEqual(len(sessions), 1)
            self.assertEqual(sessions[0]["id"], "sess-123")
            self.assertEqual(sessions[0]["state"], "needs_response")
            self.assertEqual(sessions[0]["workspace"], "/home/omarchy/Projects/omalink")
            self.assertEqual(len(sessions[0]["pending_questions"]), 1)
            self.assertEqual(sessions[0]["pending_questions"][0]["question"], "Publish v3.1.0 now?")

            tr = omarchy_sessions.read_session_transcript("agy", "sess-123", limit=10, agy_root=root)
            self.assertTrue(tr["ok"])
            self.assertEqual(len(tr["messages"]), 2)
            self.assertEqual(tr["messages"][0]["role"], "user")
            self.assertEqual(tr["messages"][1]["role"], "question")

            # Closing/dismissing removes it until new steps arrive
            closed = omarchy_sessions.close_session(
                "agy", "sess-123", step_count=4, config_dir=root / "cfg", check_live_procs=False
            )
            self.assertTrue(closed["ok"])
            after_close = omarchy_sessions.discover_sessions(
                limit=5, agy_root=root, claude_root=root / "none", config_dir=root / "cfg"
            )
            self.assertEqual(after_close, [])

    def test_session_send_and_close_http_endpoints(self) -> None:
        async def run() -> None:
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token="sess-tok", allow_mock=True)
            await bridge.start()
            try:
                port = bridge.bound_port
                code, res = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/sessions/mock/conv-42/send",
                    "POST",
                    "sess-tok",
                    {"message": "Continue building feature X", "mode": "resume"},
                )
                self.assertEqual(code, 201)
                self.assertTrue(res["ok"])
                self.assertEqual(res["task"]["conversation_id"], "conv-42")
                self.assertEqual(res["task"]["prompt"], "Continue building feature X")

                with mock.patch("omarchy_sessions.close_session", return_value={"ok": True, "session_id": "conv-42", "message": "Closed"}):
                    with mock.patch("omarchy_sessions.discover_sessions", return_value=[]):
                        code2, res2 = await asyncio.to_thread(
                            _http_json,
                            f"http://127.0.0.1:{port}/api/sessions/mock/conv-42/close",
                            "POST",
                            "sess-tok",
                            {"step_count": 4},
                        )
                        self.assertEqual(code2, 200)
                        self.assertTrue(res2["ok"])
            finally:
                await bridge.stop()

        asyncio.run(run())

    def test_security_auth_before_body_query_rejection_rate_limit_and_symlinks(self) -> None:
        import subprocess
        import omarchy_files

        # 1. Symlink safety: rename & trash act on the symlink itself, NEVER its target!
        with tempfile.TemporaryDirectory() as tmpdir:
            base = Path(tmpdir)
            target_file = base / "important_target.txt"
            target_file.write_text("DO NOT TOUCH", encoding="utf-8")
            link_path = base / "my_link.txt"
            os.symlink(target_file, link_path)

            renamed = omarchy_files.rename_entry_sync(str(link_path), "renamed_link.txt")
            self.assertTrue(renamed["ok"])
            new_link = base / "renamed_link.txt"
            self.assertTrue(new_link.is_symlink())
            self.assertFalse(os.path.lexists(link_path))
            self.assertTrue(target_file.exists())
            self.assertEqual(target_file.read_text(encoding="utf-8"), "DO NOT TOUCH")

            # Verify trash invokes `gio trash -- <symlink_path>` (NOT target_file)
            called_cmds: list[list[str]] = []

            def fake_run(cmd: list[str], **_kw: object) -> subprocess.CompletedProcess[str]:
                called_cmds.append(list(cmd))
                return subprocess.CompletedProcess(cmd, 0, "", "")

            with mock.patch("shutil.which", return_value="/usr/bin/gio"):
                with mock.patch("subprocess.run", side_effect=fake_run):
                    trashed = omarchy_files.trash_entry_sync(str(new_link))
                    self.assertTrue(trashed["ok"])
            self.assertEqual(called_cmds[0][-1], str(new_link))
            self.assertNotEqual(called_cmds[0][-1], str(target_file.resolve()))
            self.assertTrue(target_file.exists())

        # 2. Unauthenticated huge Content-Length rejected IMMEDIATELY without buffering,
        #    query-string ?token= rejected, and rate-limiter enforces 429
        async def run_net_checks() -> None:
            strong_tok = generate_pairing_token()
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token=strong_tok)
            await bridge.start()
            port = bridge.bound_port
            try:
                # Query-string token must be rejected
                r, w = await asyncio.open_connection("127.0.0.1", port)
                w.write(
                    f"GET /api/status?token={strong_tok} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode()
                )
                await w.drain()
                line = (await asyncio.wait_for(r.readline(), timeout=2.0)).decode()
                self.assertIn("401", line)
                w.close()
                await w.wait_closed()

                # Unauthenticated POST claiming 500 MB body (sending 0 body bytes) must return 401 immediately!
                r2, w2 = await asyncio.open_connection("127.0.0.1", port)
                w2.write(
                    (
                        f"POST /api/files/upload HTTP/1.1\r\n"
                        f"Host: 127.0.0.1:{port}\r\n"
                        "Content-Length: 500000000\r\n\r\n"
                    ).encode()
                )
                await w2.drain()
                line2 = (await asyncio.wait_for(r2.readline(), timeout=2.0)).decode()
                self.assertIn("401", line2)
                w2.close()
                await w2.wait_closed()

                # Trigger auth rate-limit (429) after repeated failures
                got_429 = False
                for _ in range(10):
                    rr, ww = await asyncio.open_connection("127.0.0.1", port)
                    ww.write(
                        f"GET /api/status HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nAuthorization: Bearer wrong\r\n\r\n".encode()
                    )
                    await ww.drain()
                    st = (await asyncio.wait_for(rr.readline(), timeout=2.0)).decode()
                    ww.close()
                    await ww.wait_closed()
                    if "429" in st:
                        got_429 = True
                        break
                self.assertTrue(got_429, "Expected 429 Too Many Requests after repeated failed auth attempts")
            finally:
                await bridge.stop()

        asyncio.run(run_net_checks())

    def test_status_helper_fails_closed_on_tls_error(self) -> None:
        import importlib.util
        import ssl

        status_path = Path(__file__).resolve().parent.parent / "omarchy-plugin" / "status.py"
        spec = importlib.util.spec_from_file_location("omalink_status_helper", status_path)
        self.assertIsNotNone(spec)
        status_mod = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(status_mod)

        # 1. If build_local_ssl_context returns None (missing/invalid cert), fail closed without network call
        with mock.patch.object(status_mod, "build_local_ssl_context", return_value=None):
            with mock.patch.object(status_mod.request, "urlopen") as mocked_open:
                res, used_tls = status_mod._local_request(7842, "/api/status", "secret-token")
                self.assertIsNone(res)
                self.assertFalse(used_tls)
                mocked_open.assert_not_called()

        # 2. If HTTPS raises SSLError or URLError, fail closed and NEVER retry over plain HTTP
        seen_urls: list[str] = []

        def fail_tls(req, timeout=1.5, context=None):
            seen_urls.append(req.full_url)
            raise ssl.SSLError("CERTIFICATE_VERIFY_FAILED")

        dummy_ctx = ssl.create_default_context()
        with mock.patch.object(status_mod, "build_local_ssl_context", return_value=dummy_ctx):
            with mock.patch.object(status_mod.request, "urlopen", side_effect=fail_tls):
                res, used_tls = status_mod._local_request(7842, "/api/status", "secret-token")
                self.assertIsNone(res)
                self.assertFalse(used_tls)
                self.assertEqual(seen_urls, ["https://127.0.0.1:7842/api/status"])

    def test_push_clipboard_no_history_fallback_and_single_target(self) -> None:
        async def run_clip_checks() -> None:
            tok = generate_pairing_token()
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token=tok)
            await bridge.start()
            port = bridge.bound_port
            try:
                # 1. Empty current clipboard must return 400 and NEVER fall back to history[0]
                with mock.patch.object(
                    omarchy_continuity, "get_clipboard_sync", return_value={"ok": True, "text": ""}
                ), mock.patch.object(
                    omarchy_continuity, "read_clipboard_history_sync", return_value=["stale-secret"]
                ):
                    code, payload = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/continuity/push-clipboard",
                        "POST",
                        tok,
                        {"target_device": "Pixel 8"},
                    )
                    self.assertEqual(code, 400)
                    self.assertFalse(payload.get("ok", True))

                # 2. Multiple connected clients or connection switches with identical device_name ("Pixel 8")
                #    must be disambiguated by per-connection client_id and never deliver to a replacement connection
                class DummyClient:
                    def __init__(self, client_id: str, name: str) -> None:
                        self.client_id = client_id
                        self.device_name = name
                        self.closed = False
                        self.sent: list[dict] = []

                    async def send_json(self, msg: dict) -> None:
                        self.sent.append(msg)

                c_pixel_1 = DummyClient("conn-phone-1", "Pixel 8")
                c_pixel_2 = DummyClient("conn-phone-2", "Pixel 8")
                bridge.ws_clients = {c_pixel_2}  # type: ignore[assignment]

                with mock.patch.object(
                    omarchy_continuity, "get_clipboard_sync", return_value={"ok": True, "text": "live-clip"}
                ), mock.patch.object(
                    omarchy_continuity, "read_clipboard_history_sync", return_value=["live-clip", "older-clip"]
                ):
                    # Missing target_client_id -> 409 Conflict, 0 messages sent
                    code_missing, _ = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/continuity/push-clipboard",
                        "POST",
                        tok,
                        {"target_device": "Pixel 8"},
                    )
                    self.assertEqual(code_missing, 409)
                    self.assertEqual(len(c_pixel_2.sent), 0)

                    # Connection switched from Phone 1 ("conn-phone-1", "Pixel 8") to Phone 2 ("conn-phone-2", "Pixel 8")
                    # while Phone 1's card is still displayed -> 409 Conflict, 0 messages sent to Phone 2!
                    code_switched, _ = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/continuity/push-clipboard",
                        "POST",
                        tok,
                        {"target_client_id": "conn-phone-1", "target_device": "Pixel 8"},
                    )
                    self.assertEqual(code_switched, 409)
                    self.assertEqual(len(c_pixel_2.sent), 0)

                    # Exact bound target_client_id ("conn-phone-2") -> 200 OK, sends ONLY current text (no history!)
                    bridge.ws_clients = {c_pixel_1, c_pixel_2}  # type: ignore[assignment]
                    code_ok, res_ok = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/continuity/push-clipboard",
                        "POST",
                        tok,
                        {"target_client_id": "conn-phone-2", "target_device": "Pixel 8"},
                    )
                    self.assertEqual(code_ok, 200)
                    self.assertTrue(res_ok.get("ok"))
                    self.assertEqual(len(c_pixel_2.sent), 1)
                    self.assertEqual(c_pixel_2.sent[0]["data"], {"text": "live-clip"})
                    self.assertNotIn("history", c_pixel_2.sent[0]["data"])
                    self.assertEqual(len(c_pixel_1.sent), 0)
            finally:
                bridge.ws_clients.clear()
                await bridge.stop()

        asyncio.run(run_clip_checks())

    def test_status_helper_requires_verified_deployment_before_starting(self) -> None:
        import hashlib
        import importlib.util

        status_path = Path(__file__).resolve().parent.parent / "omarchy-plugin" / "status.py"
        spec = importlib.util.spec_from_file_location("omalink_status_verify_test", status_path)
        self.assertIsNotNone(spec)
        status_mod = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(status_mod)

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            xdg = root / "config"
            install_dir = root / "install"
            (install_dir / "bridge").mkdir(parents=True)
            (install_dir / "manifest.json").write_text(json.dumps({"version": "3.7.2"}), encoding="utf-8")
            for rel in status_mod.BRIDGE_INTEGRITY_FILES:
                if rel == "manifest.json":
                    continue
                (install_dir / rel).write_text(f"# {rel}\n", encoding="utf-8")

            bridge_script = (install_dir / "bridge" / "omarchy_wizard_bridge.py").resolve()
            unit_dir = xdg / "systemd" / "user"
            unit_dir.mkdir(parents=True)
            unit_file = unit_dir / status_mod.SERVICE_UNIT
            unit_file.write_text(
                "[Unit]\nDescription=Test\n\n[Service]\n"
                f"ExecStart=/usr/bin/python3 {bridge_script} --host 0.0.0.0 --port 7842 --tls\n",
                encoding="utf-8",
            )

            digests = {
                rel: hashlib.sha256((install_dir / rel).read_bytes()).hexdigest()
                for rel in status_mod.BRIDGE_INTEGRITY_FILES
            }
            deploy_dir = xdg / "omalink"
            deploy_dir.mkdir(parents=True)
            deploy_file = deploy_dir / status_mod.DEPLOYMENT_FILE

            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(xdg)}, clear=False), \
                 mock.patch.object(status_mod, "read_plugin_version", return_value="3.7.2"), \
                 mock.patch.object(status_mod, "_local_request", return_value=(None, False)), \
                 mock.patch.object(status_mod.shutil, "which", return_value="/usr/bin/systemctl"), \
                 mock.patch.object(status_mod.subprocess, "run") as mocked_run, \
                 mock.patch.object(status_mod.subprocess, "Popen") as mocked_popen:

                # 1. Missing deployment.json must fail closed without touching systemd or Popen
                ok, reason = status_mod.verify_installed_deployment()
                self.assertFalse(ok)
                self.assertIn("install.sh", reason)
                snap = status_mod.toggle_bridge("on", 7842)
                self.assertFalse(snap["bridgeVerified"])
                self.assertTrue(snap.get("error"))
                mocked_run.assert_not_called()
                mocked_popen.assert_not_called()

                # 2. Unverified deployment (verified=False) must fail closed
                deploy_meta = {
                    "verified": False,
                    "version": "3.7.2",
                    "install_dir": str(install_dir),
                    "bridge_script": str(bridge_script),
                    "service_unit": status_mod.SERVICE_UNIT,
                    "digests": digests,
                }
                deploy_file.write_text(json.dumps(deploy_meta), encoding="utf-8")
                self.assertFalse(status_mod.verify_installed_deployment()[0])

                # 3. Version mismatch must fail closed
                deploy_meta["verified"] = True
                deploy_meta["version"] = "3.7.1"
                deploy_file.write_text(json.dumps(deploy_meta), encoding="utf-8")
                self.assertFalse(status_mod.verify_installed_deployment()[0])

                # 4. Tampered bridge file must fail closed
                deploy_meta["version"] = "3.7.2"
                deploy_file.write_text(json.dumps(deploy_meta), encoding="utf-8")
                self.assertTrue(status_mod.verify_installed_deployment()[0])
                (install_dir / "bridge" / "omarchy_wizard_bridge.py").write_text("# tampered\n", encoding="utf-8")
                self.assertFalse(status_mod.verify_installed_deployment()[0])

                # 5. Restored file passes verification and starts via systemctl only (never Popen)
                (install_dir / "bridge" / "omarchy_wizard_bridge.py").write_text(
                    "# bridge/omarchy_wizard_bridge.py\n", encoding="utf-8"
                )
                self.assertTrue(status_mod.verify_installed_deployment()[0])
                with mock.patch.object(status_mod.time, "sleep"):
                    status_mod.toggle_bridge("on", 7842)
                mocked_run.assert_called_once_with(
                    ["systemctl", "--user", "start", status_mod.SERVICE_UNIT], check=False, timeout=5
                )
                mocked_popen.assert_not_called()

    def test_status_helper_reads_bounded_reply_from_stdin_only(self) -> None:
        import importlib.util
        import io
        import subprocess
        import sys

        status_path = Path(__file__).resolve().parent.parent / "omarchy-plugin" / "status.py"
        spec = importlib.util.spec_from_file_location("omalink_status_reply_test", status_path)
        self.assertIsNotNone(spec)
        status_mod = importlib.util.module_from_spec(spec)
        assert spec.loader is not None
        spec.loader.exec_module(status_mod)

        # JSON payload over stdin preserves newlines safely
        payload = json.dumps({"text": "On my way!\nSee you soon"}).encode("utf-8") + b"\n"
        self.assertEqual(status_mod.read_reply_text_from_stdin(io.BytesIO(payload)), "On my way!\nSee you soon")

        # Plain text line over stdin works
        self.assertEqual(status_mod.read_reply_text_from_stdin(io.BytesIO(b"Sounds good\n")), "Sounds good")

        # Oversized stdin payload is rejected
        oversized = (b"a" * (status_mod.MAX_REPLY_STDIN_BYTES + 64)) + b"\n"
        self.assertEqual(status_mod.read_reply_text_from_stdin(io.BytesIO(oversized)), "")

        # Legacy --reply-text CLI argument must be rejected by argparse
        proc = subprocess.run(
            [sys.executable, str(status_path), "--reply-id", "msg-1", "--reply-text", "secret"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("unrecognized arguments", proc.stderr)

    def test_otp_extraction_call_media_pause_and_image_clipboard(self) -> None:
        # 1. OTP extraction detects real 2FA codes and skips non-OTP numbers/years
        self.assertEqual(omarchy_continuity.extract_otp_code("Your verification code is 482910"), "482910")
        self.assertEqual(omarchy_continuity.extract_otp_code("GitHub 2FA OTP: 123-456"), "123456")
        self.assertEqual(omarchy_continuity.extract_otp_code("Copyright 2026 All rights reserved"), "")
        self.assertEqual(omarchy_continuity.extract_otp_code("Meet at 1234 Main St"), "")

        # 2. Auto-pause desktop media on incoming call and resume on call end
        omarchy_continuity._PAUSED_MEDIA_BUS = ""
        dispatched: list[tuple[str, dict]] = []

        def fake_dispatch(action: str, params: dict):
            dispatched.append((action, params))
            return True, f"ran {action}"

        with mock.patch.object(
            omarchy_control,
            "_read_media_players",
            return_value=({"bus_name": "org.mpris.MediaPlayer2.spotify", "status": "Playing"}, []),
        ), mock.patch.object(omarchy_control, "_dispatch_media_action", side_effect=fake_dispatch):
            paused = omarchy_continuity.handle_call_media_pause_sync("ringing", auto_pause=True)
            self.assertEqual(paused["action"], "paused")
            self.assertEqual(dispatched[0][0], "media.pause")

            resumed = omarchy_continuity.handle_call_media_pause_sync("idle", auto_pause=True)
            self.assertEqual(resumed["action"], "resumed")
            self.assertEqual(dispatched[1][0], "media.play")

        # 3. Image clipboard rejects invalid PNG header
        bad_img = omarchy_continuity.set_clipboard_image_sync(b"not-a-png")
        self.assertFalse(bad_img["ok"])

    def test_git_diff_file_search_dev_ports_and_push_file_endpoints(self) -> None:
        import subprocess

        async def run_feature_checks() -> None:
            tok = generate_pairing_token()
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token=tok)
            await bridge.start()
            port = bridge.bound_port
            try:
                with tempfile.TemporaryDirectory() as tmpdir:
                    repo = Path(tmpdir)
                    subprocess.run(["git", "-C", str(repo), "init"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@omalink.local"], check=True)
                    subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True)
                    sample = repo / "hello.py"
                    sample.write_text("print('v1')\n", encoding="utf-8")
                    subprocess.run(["git", "-C", str(repo), "add", "hello.py"], check=True)
                    subprocess.run(["git", "-C", str(repo), "commit", "-m", "init"], check=True, stdout=subprocess.DEVNULL)
                    sample.write_text("print('v2')\n", encoding="utf-8")

                    # 1. GET /api/sessions/diff
                    code, diff_res = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/sessions/diff?workspace={quote(str(repo))}",
                        "GET",
                        tok,
                    )
                    self.assertEqual(code, 200)
                    self.assertTrue(diff_res["ok"])
                    self.assertEqual(diff_res["files"][0]["path"], "hello.py")
                    self.assertIn("+print('v2')", diff_res["diff"])

                    # 2. GET /api/files/search
                    code_s, search_res = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/files/search?root={quote(str(repo))}&q=hello",
                        "GET",
                        tok,
                    )
                    self.assertEqual(code_s, 200)
                    self.assertEqual(search_res["matches"][0]["name"], "hello.py")

                    # 3. POST /api/sessions/git-action (revert_file)
                    code_g, git_res = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/sessions/git-action",
                        "POST",
                        tok,
                        {"workspace": str(repo), "action": "revert_file", "path": "hello.py"},
                    )
                    self.assertEqual(code_g, 200)
                    self.assertTrue(git_res["ok"])
                    self.assertEqual(sample.read_text(encoding="utf-8"), "print('v1')\n")

                    # 4. POST /api/continuity/push-file delivers file_offer to bound phone client
                    class DummyPhone:
                        def __init__(self) -> None:
                            self.client_id = "phone-drop-1"
                            self.device_name = "Pixel 9"
                            self.closed = False
                            self.sent: list[dict] = []

                        async def send_json(self, msg: dict) -> None:
                            self.sent.append(msg)

                    phone = DummyPhone()
                    bridge.ws_clients = {phone}  # type: ignore[assignment]
                    code_f, file_res = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/continuity/push-file",
                        "POST",
                        tok,
                        {"path": str(sample), "target_client_id": "phone-drop-1"},
                    )
                    self.assertEqual(code_f, 200)
                    self.assertTrue(file_res["ok"])
                    self.assertEqual(len(phone.sent), 1)
                    self.assertEqual(phone.sent[0]["type"], "continuity.file_offer")
                    self.assertEqual(phone.sent[0]["data"]["name"], "hello.py")

                    # 5. GET /api/system/ports
                    code_p, ports_res = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/system/ports",
                        "GET",
                        tok,
                    )
                    self.assertEqual(code_p, 200)
                    self.assertTrue(ports_res["ok"])
                    self.assertIsInstance(ports_res["ports"], list)

                    # 6. POST /api/security/challenge -> GET -> POST /respond (single-use biometric approval)
                    code_c, chal = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/security/challenge",
                        "POST",
                        tok,
                        {"title": "Approve SSH", "subtitle": "git push origin main", "ttl": 30},
                    )
                    self.assertEqual(code_c, 201)
                    nonce = chal["nonce"]
                    self.assertEqual(phone.sent[-1]["type"], "security.challenge")
                    self.assertEqual(phone.sent[-1]["data"]["nonce"], nonce)

                    code_r, resp_r = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/security/challenge/{nonce}/respond",
                        "POST",
                        tok,
                        {"approved": True},
                    )
                    self.assertEqual(code_r, 200)
                    self.assertEqual(resp_r["status"], "approved")

                    # Replay of same nonce must fail with 410 Gone
                    code_replay, _ = await asyncio.to_thread(
                        _http_json,
                        f"http://127.0.0.1:{port}/api/security/challenge/{nonce}/respond",
                        "POST",
                        tok,
                        {"approved": False},
                    )
                    self.assertEqual(code_replay, 410)
            finally:
                bridge.ws_clients.clear()
                await bridge.stop()

        asyncio.run(run_feature_checks())

    def test_v390_apple_continuity_suite(self) -> None:
        import subprocess
        import urllib.error
        import urllib.request
        import zipfile
        import omarchy_continuity
        import omarchy_desktop

        async def run_continuity_checks() -> None:
            tok = generate_pairing_token()
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token=tok)
            await bridge.start()
            port = bridge.bound_port
            try:
                class DummyPhone:
                    def __init__(self, cid: str = "phone-cont-1") -> None:
                        self.client_id = cid
                        self.device_name = "Pixel 9 Pro"
                        self.proximity_auto_lock = False
                        self.closed = False
                        self.sent: list[dict] = []

                    async def send_json(self, msg: dict) -> None:
                        self.sent.append(msg)

                phone = DummyPhone()
                bridge.ws_clients = {phone}  # type: ignore[assignment]

                with tempfile.TemporaryDirectory() as tmpdir:
                    root = Path(tmpdir)
                    outside_secret = root / "outside_secret.txt"
                    outside_secret.write_text("TOP SECRET", encoding="utf-8")

                    drop_dir = root / "project_bundle"
                    drop_dir.mkdir()
                    (drop_dir / "readme.md").write_text("# Hello AirDrop\n", encoding="utf-8")
                    os.symlink(outside_secret, drop_dir / "sneaky_link.txt")

                    with mock.patch("omarchy_files.Path.home", return_value=root):
                        # 1a. Direct symlink AirDrop must be rejected (403 Forbidden)
                        code_sym, _ = await asyncio.to_thread(
                            _http_json,
                            f"http://127.0.0.1:{port}/api/continuity/push-file",
                            "POST",
                            tok,
                            {"path": str(drop_dir / "sneaky_link.txt"), "target_client_id": phone.client_id},
                        )
                        self.assertEqual(code_sym, 403)

                        # 1b. Folder AirDrop auto-zips regular files while skipping symlinks
                        code_zip, zip_res = await asyncio.to_thread(
                            _http_json,
                            f"http://127.0.0.1:{port}/api/continuity/push-file",
                            "POST",
                            tok,
                            {"path": str(drop_dir), "target_client_id": phone.client_id},
                        )
                        self.assertEqual(code_zip, 200)
                        self.assertTrue(zip_res["ok"])
                        self.assertEqual(zip_res["offer"]["name"], "project_bundle.zip")
                        offered_path = phone.sent[-1]["data"]["path"]
                        with zipfile.ZipFile(offered_path, "r") as zf:
                            names = zf.namelist()
                            self.assertIn("readme.md", names)
                            self.assertNotIn("sneaky_link.txt", names)

                # 2. Reverse Handoff (Desktop -> Phone) scheme allowlist & target_client_id scoping
                code_bad_scheme, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/push-handoff",
                    "POST",
                    tok,
                    {"url": "javascript:alert(1)", "target_client_id": phone.client_id},
                )
                self.assertEqual(code_bad_scheme, 400)

                code_mismatch, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/push-handoff",
                    "POST",
                    tok,
                    {"url": "https://omarchy.org", "target_client_id": "wrong-client"},
                )
                self.assertEqual(code_mismatch, 409)

                code_ho, ho_res = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/push-handoff",
                    "POST",
                    tok,
                    {"url": "https://omarchy.org/docs", "target_client_id": phone.client_id},
                )
                self.assertEqual(code_ho, 200)
                self.assertTrue(ho_res["ok"])
                self.assertEqual(phone.sent[-1]["type"], "continuity.handoff_to_phone")
                self.assertEqual(phone.sent[-1]["data"]["url"], "https://omarchy.org/docs")

                # 3. Call Control lifecycle (ringing -> accept -> decline)
                with mock.patch("omarchy_continuity.shutil.which", return_value=None):
                    omarchy_continuity.send_desktop_notification_sync(
                        title="Incoming Call",
                        body="Mobile",
                        category="call",
                        caller="Alice",
                    )
                self.assertEqual(omarchy_continuity.get_active_call_state()["state"], "ringing")

                code_ans, ans_res = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/call-action",
                    "POST",
                    tok,
                    {"action": "accept"},
                )
                self.assertEqual(code_ans, 200)
                self.assertTrue(ans_res["ok"])
                self.assertEqual(phone.sent[-1]["type"], "phone.call_action")
                self.assertEqual(phone.sent[-1]["data"]["action"], "accept")
                self.assertEqual(omarchy_continuity.get_active_call_state()["state"], "active")

                code_end, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/call-action",
                    "POST",
                    tok,
                    {"action": "decline"},
                )
                self.assertEqual(code_end, 200)
                self.assertIsNone(omarchy_continuity.get_active_call_state())

                # 4. Cellular status + Personal Hotspot trigger
                code_dev, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/device",
                    "POST",
                    tok,
                    {
                        "name": "Pixel 9 Pro",
                        "battery": 88,
                        "charging": False,
                        "network_type": "5G",
                        "signal_bars": 4,
                        "hotspot_active": True,
                    },
                )
                self.assertEqual(code_dev, 200)
                code_st, st_res = await asyncio.to_thread(
                    _http_json, f"http://127.0.0.1:{port}/api/status", "GET", tok
                )
                self.assertEqual(code_st, 200)
                self.assertEqual(st_res["phone"]["network_type"], "5G")
                self.assertEqual(st_res["phone"]["signal_bars"], 4)
                self.assertTrue(st_res["phone"]["hotspot_active"])

                code_hs, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/continuity/hotspot",
                    "POST",
                    tok,
                    {"enable": True},
                )
                self.assertEqual(code_hs, 200)
                self.assertEqual(phone.sent[-1]["type"], "phone.hotspot_request")

                # 5. Sidecar headless Hyprland output create/remove
                hypr_calls: list[list[str]] = []

                def fake_hypr_run(cmd: list[str], **_kw: object) -> subprocess.CompletedProcess[str]:
                    hypr_calls.append(list(cmd))
                    if cmd[:2] == ["hyprctl", "monitors"]:
                        return subprocess.CompletedProcess(cmd, 0, "[]", "")
                    return subprocess.CompletedProcess(cmd, 0, "ok", "")

                with mock.patch("omarchy_desktop.shutil.which", return_value="/usr/bin/hyprctl"):
                    with mock.patch("omarchy_desktop.subprocess.run", side_effect=fake_hypr_run):
                        sc_on = omarchy_desktop.set_sidecar_display_sync(True, 1280, 800)
                        self.assertTrue(sc_on["ok"])
                        self.assertTrue(sc_on["enabled"])
                        self.assertTrue(
                            any(c[1:4] == ["output", "create", "headless"] for c in hypr_calls)
                        )

                # 6. Loopback Phone Mirror viewer nonce gate
                bridge.mirror_viewer_nonce = "secret-viewer-nonce-123"
                with self.assertRaises(urllib.error.HTTPError) as bad_viewer:
                    await asyncio.to_thread(
                        urllib.request.urlopen,
                        f"http://127.0.0.1:{port}/phone-mirror?v=wrong",
                        timeout=2.0,
                    )
                self.assertEqual(bad_viewer.exception.code, 403)

                def _fetch_viewer() -> tuple[int, str]:
                    with urllib.request.urlopen(
                        f"http://127.0.0.1:{port}/phone-mirror?v=secret-viewer-nonce-123",
                        timeout=2.0,
                    ) as resp:
                        return resp.status, resp.read().decode("utf-8")

                v_status, v_html = await asyncio.to_thread(_fetch_viewer)
                self.assertEqual(v_status, 200)
                self.assertIn("OmaLink Phone Mirror", v_html)
            finally:
                bridge.ws_clients.clear()
                await bridge.stop()

        asyncio.run(run_continuity_checks())

    def test_security_audit_hardening(self) -> None:
        import omarchy_files

        # 1. Loopback /8 normalization prevents rate-limiter eviction
        self.assertEqual(OmarchyWizardBridge._normalize_peer_key("127.0.0.1"), "loopback")
        self.assertEqual(OmarchyWizardBridge._normalize_peer_key("127.42.99.7"), "loopback")
        self.assertEqual(OmarchyWizardBridge._normalize_peer_key("::1"), "loopback")

        # 2. Ancestor directory guard blocks trashing/renaming ~/.config & reading /proc/self/environ
        with self.assertRaises(PermissionError):
            omarchy_files.read_file_bytes_sync("/proc/self/environ")
        with tempfile.TemporaryDirectory() as tmpdir:
            fake_home = Path(tmpdir)
            (fake_home / ".config" / "omalink").mkdir(parents=True)
            with mock.patch("omarchy_files.Path.home", return_value=fake_home), mock.patch.dict(
                os.environ, {"XDG_CONFIG_HOME": str(fake_home / ".config")}, clear=False
            ):
                with self.assertRaises(PermissionError):
                    omarchy_files.trash_entry_sync(str(fake_home / ".config"))
                with self.assertRaises(PermissionError):
                    omarchy_files.rename_entry_sync(str(fake_home / ".config"), "config_bak")

        # 3. HTTP security gates: agent allowlist, conversation_id flag-injection, & system.unlock challenge
        async def run_hardening_checks() -> None:
            tok = generate_pairing_token()
            bridge = OmarchyWizardBridge(host="127.0.0.1", port=0, token=tok)
            await bridge.start()
            port = bridge.bound_port
            try:
                # Arbitrary binary & unenabled mock rejected
                code_bin, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/tasks",
                    "POST",
                    tok,
                    {"prompt": "hi", "agent": "/bin/sh"},
                )
                self.assertEqual(code_bin, 400)

                code_mock, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/tasks",
                    "POST",
                    tok,
                    {"prompt": "hi", "agent": "mock"},
                )
                self.assertEqual(code_mock, 400)

                # Flag injection in conversation_id rejected
                code_flag, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/tasks",
                    "POST",
                    tok,
                    {"prompt": "hi", "agent": "agy", "conversation_id": "--dangerously-skip-permissions"},
                )
                self.assertEqual(code_flag, 400)

                # /api/agent/default rejects arbitrary strings
                code_def, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/agent/default",
                    "POST",
                    tok,
                    {"agent": "../../etc/passwd"},
                )
                self.assertEqual(code_def, 400)

                # system.unlock without biometric challenge_nonce rejected with 403
                code_unl, _ = await asyncio.to_thread(
                    _http_json,
                    f"http://127.0.0.1:{port}/api/system/action",
                    "POST",
                    tok,
                    {"action": "system.unlock"},
                )
                self.assertEqual(code_unl, 403)
            finally:
                await bridge.stop()

        asyncio.run(run_hardening_checks())


if __name__ == "__main__":
    unittest.main()
