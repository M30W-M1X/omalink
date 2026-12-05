#!/usr/bin/env python3
"""PipeWire desktop-to-phone live PCM audio streaming for OmaLink.

Captures the desktop monitor sink via `pw-record` (48 kHz, stereo, signed 16-bit LE)
in 20 ms chunks (3840 bytes/frame) and yields raw binary PCM frames for `/ws/audio`.
"""

from __future__ import annotations

import asyncio
import shutil
from typing import AsyncIterator

import omarchy_continuity

SAMPLE_RATE = 48000
CHANNELS = 2
SAMPLE_WIDTH = 2  # s16le
FRAME_MS = 20
FRAME_BYTES = SAMPLE_RATE * CHANNELS * SAMPLE_WIDTH * FRAME_MS // 1000  # 3840 bytes


def is_audio_stream_available() -> bool:
    env = omarchy_continuity.resolve_session_env()
    return shutil.which("pw-record", path=env.get("PATH")) is not None


async def stream_desktop_audio_frames(
    stop_event: asyncio.Event,
    *,
    sample_rate: int = SAMPLE_RATE,
    channels: int = CHANNELS,
) -> AsyncIterator[bytes]:
    """Spawn `pw-record` on the default monitor sink and yield 20 ms s16le PCM frames."""
    env = omarchy_continuity.resolve_session_env()
    pw_record = shutil.which("pw-record", path=env.get("PATH"))
    if not pw_record:
        return

    cmd = [
        pw_record,
        "--target=@DEFAULT_AUDIO_SINK@.monitor",
        f"--rate={sample_rate}",
        f"--channels={channels}",
        "--format=s16",
        "--raw",
        "-",
    ]
    proc = await asyncio.create_subprocess_exec(
        *cmd,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
        env=env,
    )
    frame_bytes = sample_rate * channels * SAMPLE_WIDTH * FRAME_MS // 1000
    try:
        assert proc.stdout is not None
        while not stop_event.is_set():
            try:
                chunk = await asyncio.wait_for(proc.stdout.readexactly(frame_bytes), timeout=1.0)
            except asyncio.TimeoutError:
                continue
            except asyncio.IncompleteReadError:
                break
            yield chunk
    finally:
        if proc.returncode is None:
            proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), timeout=1.5)
            except asyncio.TimeoutError:
                proc.kill()


def is_audio_playback_available() -> bool:
    env = omarchy_continuity.resolve_session_env()
    return shutil.which("pw-play", path=env.get("PATH")) is not None


class PipeWireAudioReceiver:
    """AirPlay-style audio receiver piping 48 kHz stereo s16le PCM frames into `pw-play`."""

    def __init__(self, sample_rate: int = SAMPLE_RATE, channels: int = CHANNELS) -> None:
        self.sample_rate = sample_rate
        self.channels = channels
        self.proc: asyncio.subprocess.Process | None = None

    async def start(self) -> bool:
        env = omarchy_continuity.resolve_session_env()
        pw_play = shutil.which("pw-play", path=env.get("PATH"))
        if not pw_play:
            return False
        self.proc = await asyncio.create_subprocess_exec(
            pw_play,
            f"--rate={self.sample_rate}",
            f"--channels={self.channels}",
            "--format=s16",
            "-",
            stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
            env=env,
        )
        return True

    async def write_pcm(self, chunk: bytes) -> bool:
        if not self.proc or not self.proc.stdin or self.proc.returncode is not None:
            return False
        try:
            self.proc.stdin.write(chunk)
            await self.proc.stdin.drain()
            return True
        except (BrokenPipeError, ConnectionResetError, OSError):
            return False

    async def close(self) -> None:
        if not self.proc:
            return
        try:
            if self.proc.stdin:
                self.proc.stdin.close()
        except Exception:
            pass
        if self.proc.returncode is None:
            self.proc.terminate()
            try:
                await asyncio.wait_for(self.proc.wait(), timeout=1.5)
            except asyncio.TimeoutError:
                self.proc.kill()
        self.proc = None
